-- The game side of the query catalog (library/library-spec.json "tools"; docs/contracts.md
-- section 5.2). One entry per query:
--
--   fetch(args) -> plain table or nil     nil means unknown: the panel keeps the defaults
--   events      events after which the result may have changed
--   interval    optional seconds between runs, for values no event announces
--
-- Every row is built field by field from guarded reads (Addon.plain*). API tables are never
-- passed through, so no secret value, function or game object reaches a panel. Each fetch
-- returns fresh tables: the renderer compares results to skip repaints.
--
-- Results keep within the library's limits, so live data never breaks a panel: names are never
-- null (a fallback is used until the game has the data), text is cut to 80 bytes, every
-- maximum is at least 1 and lists stop at MAX_ROWS.
local _, ns = ...
local Addon = ns.FrameCraft.Addon

local Queries = {}
Addon.Queries = Queries

local MAX_ROWS = 40
local MAX_TEXT = 80
Queries.MAX_ROWS = MAX_ROWS

local floor = math.floor
local plain, plainNumber, plainString = Addon.plain, Addon.plainNumber, Addon.plainString
local truncate = Addon.truncate

local function text(value, fallback)
    local s = plainString(value)
    if not s or s == "" then return fallback end
    return truncate(s, MAX_TEXT)
end

local function count(value)
    local n = plainNumber(value)
    if not n then return 0 end
    return floor(n)
end

local function atLeastOne(value)
    local n = count(value)
    if n < 1 then return 1 end
    return n
end

local function fileId(value)
    local n = plainNumber(value)
    if not n or n < 1 then return nil end
    return floor(n)
end

local function call(fn, ...)
    if type(fn) ~= "function" then return false end
    return pcall(fn, ...)
end

-- player ------------------------------------------------------------------------------------

Queries.player = {
    events = { "PLAYER_XP_UPDATE", "PLAYER_LEVEL_UP", "UPDATE_EXHAUSTION", "PLAYER_GUILD_UPDATE",
        "PLAYER_ENTERING_WORLD" },
    fetch = function()
        local _, name = call(UnitName, "player")
        local _, level = call(UnitLevel, "player")
        local _, class = call(UnitClass, "player")
        local _, race = call(UnitRace, "player")
        local _, xp = call(UnitXP, "player")
        local _, xpMax = call(UnitXPMax, "player")
        local _, rested = call(GetXPExhaustion)
        local _, guild = call(GetGuildInfo, "player")
        return {
            name = text(name, "Unknown"),
            level = count(level),
            class = text(class, "Unknown"),
            race = text(race, "Unknown"),
            xp = count(xp),
            xpMax = atLeastOne(xpMax),
            rested = count(rested),
            guild = text(guild, nil),
        }
    end,
}

-- money -------------------------------------------------------------------------------------

Queries.money = {
    events = { "PLAYER_MONEY", "PLAYER_ENTERING_WORLD" },
    fetch = function()
        local ok, copper = call(GetMoney)
        copper = ok and plainNumber(copper) or nil
        if not copper or copper < 0 then return nil end
        return { copper = floor(copper) }
    end,
}

-- bags --------------------------------------------------------------------------------------

Queries.bags = {
    events = { "BAG_UPDATE_DELAYED", "PLAYER_ENTERING_WORLD" },
    fetch = function()
        local api = C_Container
        local numSlots = api and api.GetContainerNumSlots or GetContainerNumSlots
        local numFree = api and api.GetContainerNumFreeSlots or GetContainerNumFreeSlots
        if not numSlots or not numFree then return nil end
        local lastBag = plainNumber(NUM_BAG_SLOTS) or 4
        local rows, used, total = {}, 0, 0
        for bag = 0, lastBag do
            local ok, slots = call(numSlots, bag)
            slots = ok and plainNumber(slots) or nil
            if bag == 0 and not slots then return nil end   -- not loaded yet
            if slots and slots > 0 then
                local okFree, free = call(numFree, bag)
                free = okFree and plainNumber(free) or nil
                if not free then return nil end
                local bagUsed = math.max(slots - free, 0)
                local okName, bagName = call(api and api.GetBagName or GetBagName, bag)
                local fallback = bag == 0 and text(BACKPACK_TOOLTIP, "Backpack") or ("Bag " .. bag)
                rows[#rows + 1] = { bag = bag, name = okName and text(bagName, fallback) or fallback,
                    used = floor(bagUsed), total = floor(slots) }
                used, total = used + bagUsed, total + slots
            end
        end
        if total <= 0 then return nil end
        return { used = floor(used), free = floor(total - used), total = floor(total), rows = rows }
    end,
}

-- items -------------------------------------------------------------------------------------

local function itemRow(id)
    local api = C_Item
    local getCount = api and api.GetItemCount or GetItemCount
    local ok, n = call(getCount, id)
    local name, icon
    local getInfo = api and api.GetItemInfo or GetItemInfo
    -- Returns nothing until the client has the item cached; GET_ITEM_INFO_RECEIVED follows.
    local okInfo, itemName, _, _, _, _, _, _, _, _, itemIcon = call(getInfo, id)
    if okInfo then
        name = text(itemName, nil)
        icon = fileId(itemIcon)
    end
    if icon == nil and api then
        local okIcon, value = call(api.GetItemIconByID, id)
        if okIcon then icon = fileId(value) end
    end
    return {
        itemId = id,
        name = name or ("Item " .. Addon.formatInt(id)),
        icon = icon,
        count = ok and count(n) or 0,
    }
end

-- Item names in the bags, lower-cased, to item ids: a panel can ask for "heavy mageweave
-- bandage" without the model having to know (or guess) its id. The name comes from the slot's
-- link, else from the item cache.
local function bagNameIndex()
    local index = {}
    local api = C_Container
    local numSlots = api and api.GetContainerNumSlots or GetContainerNumSlots
    local slotInfo = api and api.GetContainerItemInfo
    if not numSlots or not slotInfo then return index end
    local getInfo = C_Item and C_Item.GetItemInfo or GetItemInfo
    local lastBag = plainNumber(NUM_BAG_SLOTS) or 4
    for bag = 0, lastBag do
        local ok, slots = call(numSlots, bag)
        slots = ok and plainNumber(slots) or 0
        for slot = 1, slots do
            local okSlot, info = call(slotInfo, bag, slot)
            info = okSlot and plain(info) or nil
            local id = type(info) == "table" and plainNumber(info.itemID) or nil
            if id then
                local link = plainString(info.hyperlink)
                local name = link and string.match(link, "%[(.-)%]") or nil
                if not name then
                    local okName, itemName = call(getInfo, id)
                    name = okName and plainString(itemName) or nil
                end
                if name then index[string.lower(name)] = floor(id) end
            end
        end
    end
    return index
end

local function nameRow(name, index)
    local key = string.lower(name)
    local id = index[key]
    if not id and C_Item and C_Item.GetItemInfoInstant then
        local ok, found = call(C_Item.GetItemInfoInstant, name)   -- items the client has cached
        found = ok and plainNumber(found) or nil
        if found and found >= 1 then id = floor(found) end
    end
    if id then return itemRow(id) end
    return { itemId = 0, name = name, count = 0 }   -- not carried and not known to the client
end

Queries.items = {
    events = { "BAG_UPDATE_DELAYED", "GET_ITEM_INFO_RECEIVED", "PLAYER_ENTERING_WORLD" },
    fetch = function(args)
        local ids = type(args) == "table" and args.itemIds or nil
        local names = type(args) == "table" and args.names or nil
        local rows = {}
        if type(ids) == "table" then
            for i = 1, #ids do
                if #rows >= MAX_ROWS then break end
                local id = plainNumber(ids[i])
                if id and id >= 1 and id == floor(id) then rows[#rows + 1] = itemRow(floor(id)) end
            end
        end
        if type(names) == "table" and #names > 0 then
            local index = bagNameIndex()
            for i = 1, #names do
                if #rows >= MAX_ROWS then break end
                local name = plainString(names[i])
                if name and name ~= "" then rows[#rows + 1] = nameRow(name, index) end
            end
        end
        return { rows = rows }
    end,
}

-- professions -------------------------------------------------------------------------------

-- GetProfessions returns fixed slots with holes: primary, primary, then secondary skills.
local PROFESSION_SLOTS = 7

Queries.professions = {
    events = { "SKILL_LINES_CHANGED", "CHAT_MSG_SKILL", "PLAYER_ENTERING_WORLD" },
    fetch = function()
        local packed = { call(GetProfessions) }
        if not packed[1] then return nil end
        local rows = {}
        for slot = 1, PROFESSION_SLOTS do
            local index = plainNumber(packed[slot + 1])
            if index then
                local ok, name, icon, level, maxLevel, _, _, _, modifier = call(GetProfessionInfo, index)
                if ok and plainString(name) then
                    rows[#rows + 1] = {
                        name = text(name, "Profession"),
                        icon = fileId(icon),
                        level = count(level),
                        bonus = count(modifier),   -- from gear or buffs, not part of level
                        max = atLeastOne(maxLevel),
                        kind = slot <= 2 and "primary" or "secondary",
                    }
                end
            end
        end
        return { rows = rows }
    end,
}

-- skills ------------------------------------------------------------------------------------

-- The character sheet's skill list: weapon skills, defense, armor, languages, riding and the
-- professions again, each under its header. Classic-style clients have C_SkillInfo; older ones
-- the GetSkillLineInfo global. Like the reputation list, collapsed headers are not expanded.
local function skillLine(index)
    local api = C_SkillInfo
    if api and api.GetSkillLineInfo then
        local ok, info = call(api.GetSkillLineInfo, index)
        info = ok and plain(info) or nil
        if type(info) ~= "table" then return nil end
        return {
            id = plainNumber(info.skillID), name = info.name, isHeader = plain(info.isHeader) == true,
            rank = info.rank, bonus = info.modifier, max = info.maxRank,
        }
    end
    local ok, name, isHeader, _, rank, _, modifier, maxRank = call(GetSkillLineInfo, index)
    if not ok then return nil end
    return { name = name, isHeader = plain(isHeader) == true, rank = rank, bonus = modifier,
        max = maxRank }
end

Queries.skills = {
    events = { "SKILL_LINES_CHANGED", "PLAYER_EQUIPMENT_CHANGED", "PLAYER_ENTERING_WORLD" },
    fetch = function()
        local getCount = C_SkillInfo and C_SkillInfo.GetNumSkillLines or GetNumSkillLines
        local ok, total = call(getCount)
        total = ok and plainNumber(total) or nil
        if not total then return nil end
        local rows, group = {}, nil
        for index = 1, math.min(floor(total), 120) do
            local line = skillLine(index)
            if line then
                local name = text(line.name, nil)
                if line.isHeader then
                    group = name
                elseif name and #rows < MAX_ROWS then
                    local row = { name = name, group = group or "Other", rank = count(line.rank),
                        bonus = count(line.bonus), max = atLeastOne(line.max) }
                    if line.id then row.skillId = floor(line.id) end
                    rows[#rows + 1] = row
                end
            end
        end
        local defense
        local okDefense, base, modifier = call(UnitDefenseSkill, "player")
        base = okDefense and plainNumber(base) or nil
        if base then defense = floor(base + (plainNumber(modifier) or 0)) end
        return { defense = defense, rows = rows }
    end,
}

-- reputations -------------------------------------------------------------------------------

local STANDINGS = { "Hated", "Hostile", "Unfriendly", "Neutral", "Friendly", "Honored", "Revered",
    "Exalted" }

local function standingName(reaction)
    local n = plainNumber(reaction)
    if not n then return "Unknown" end
    n = floor(n)
    local label = plainString(_G["FACTION_STANDING_LABEL" .. Addon.formatInt(n)])
    return text(label, STANDINGS[n] or "Unknown")
end

Queries.reputations = {
    events = { "UPDATE_FACTION", "PLAYER_ENTERING_WORLD" },
    fetch = function()
        local api = C_Reputation
        if not api then return nil end
        local ok, total = call(api.GetNumFactions)
        total = ok and plainNumber(total) or nil
        if not total then return nil end
        local rows, group, watched = {}, nil, nil
        -- Only what the reputation list shows: factions under a collapsed header are not
        -- listed, and this never expands one.
        for index = 1, math.min(floor(total), 200) do
            local okData, data = call(api.GetFactionDataByIndex, index)
            data = okData and plain(data) or nil
            if type(data) == "table" then
                local name = text(data.name, nil)
                local isHeader = plain(data.isHeader) == true
                if isHeader and plain(data.isHeaderWithRep) ~= true then
                    group = name
                elseif name and #rows < MAX_ROWS then
                    local low = count(data.currentReactionThreshold)
                    local high = count(data.nextReactionThreshold)
                    local standing = count(data.currentStanding)
                    local value, top = math.max(standing - low, 0), high - low
                    if top < 1 then
                        -- The top standing has no next threshold: a full bar.
                        top = math.max(value, 1)
                        value = top
                    elseif value > top then
                        value = top
                    end
                    local row = {
                        factionId = count(data.factionID),
                        name = name,
                        group = group or "",
                        standing = standingName(data.reaction),
                        value = value,
                        max = top,
                        atWar = plain(data.atWarWith) == true,
                    }
                    rows[#rows + 1] = row
                    if plain(data.isWatched) == true then watched = name end
                end
            end
        end
        return { watched = watched, rows = rows }
    end,
}

-- quests ------------------------------------------------------------------------------------

local function objectives(questId)
    local out = {}
    local api = C_QuestLog
    local ok, list = call(api and api.GetQuestObjectives, questId)
    list = ok and plain(list) or nil
    if type(list) ~= "table" then return out end
    for i = 1, math.min(#list, 10) do
        local o = plain(list[i])
        if type(o) == "table" then
            local done = plain(o.finished) == true
            local need = count(o.numRequired)
            local have = math.min(count(o.numFulfilled), need)
            if need < 1 then
                -- An objective without a count ("Speak to ..."): one step, done or not.
                need, have = 1, done and 1 or 0
            end
            out[#out + 1] = {
                text = text(o.text, "Objective"),
                have = math.max(have, 0),
                need = need,
                done = done,
            }
        end
    end
    return out
end

Queries.quests = {
    events = { "QUEST_LOG_UPDATE", "UNIT_QUEST_LOG_CHANGED", "PLAYER_ENTERING_WORLD" },
    fetch = function()
        local api = C_QuestLog
        if not api then return nil end
        local ok, entries = call(api.GetNumQuestLogEntries)
        entries = ok and plainNumber(entries) or nil
        if not entries then return nil end
        local rows, zone = {}, ""
        for index = 1, math.min(floor(entries), 200) do
            local okInfo, info = call(api.GetInfo, index)
            info = okInfo and plain(info) or nil
            if type(info) == "table" then
                if plain(info.isHeader) == true then
                    zone = text(info.title, "")
                elseif plain(info.isHidden) ~= true and #rows < MAX_ROWS then
                    local questId = count(info.questID)
                    local okDone, done = call(api.IsComplete, questId)
                    rows[#rows + 1] = {
                        questId = questId,
                        title = text(info.title, "Quest"),
                        level = count(info.level),
                        zone = zone,
                        complete = okDone and plain(done) == true,
                        objectives = objectives(questId),
                    }
                end
            end
        end
        return { count = #rows, rows = rows }
    end,
}

-- durability --------------------------------------------------------------------------------

local SLOTS = { "Head", "Neck", "Shoulder", "Shirt", "Chest", "Waist", "Legs", "Feet", "Wrist",
    "Hands", "Finger", "Finger", "Trinket", "Trinket", "Back", "Main hand", "Off hand", "Ranged",
    "Tabard" }

Queries.durability = {
    events = { "UPDATE_INVENTORY_DURABILITY", "PLAYER_EQUIPMENT_CHANGED", "PLAYER_ENTERING_WORLD" },
    fetch = function()
        if type(GetInventoryItemDurability) ~= "function" then return nil end
        local rows, lowest = {}, 100
        for slot = 1, #SLOTS do
            local ok, current, maximum = call(GetInventoryItemDurability, slot)
            current = ok and plainNumber(current) or nil
            maximum = ok and plainNumber(maximum) or nil
            if current and maximum and maximum > 0 then
                local percent = floor(current / maximum * 100)
                rows[#rows + 1] = { slot = SLOTS[slot], current = floor(current),
                    max = floor(maximum), percent = percent }
                if percent < lowest then lowest = percent end
            end
        end
        return { lowestPercent = lowest, rows = rows }
    end,
}

-- equipment ---------------------------------------------------------------------------------

local QUALITY = {
    [0] = { "Poor", "#9d9d9d" }, [1] = { "Common", "#ffffff" }, [2] = { "Uncommon", "#1eff00" },
    [3] = { "Rare", "#0070dd" }, [4] = { "Epic", "#a335ee" }, [5] = { "Legendary", "#ff8000" },
    [6] = { "Artifact", "#e6cc80" }, [7] = { "Heirloom", "#00ccff" },
}

local function quality(value)
    local q = QUALITY[floor(plainNumber(value) or 1)] or QUALITY[1]
    return q[1], q[2]
end

Queries.equipment = {
    events = { "PLAYER_EQUIPMENT_CHANGED", "GET_ITEM_INFO_RECEIVED", "PLAYER_ENTERING_WORLD" },
    fetch = function()
        if type(GetInventoryItemID) ~= "function" then return nil end
        local getInfo = C_Item and C_Item.GetItemInfo or GetItemInfo
        local rows, levels, counted = {}, 0, 0
        for slot = 1, #SLOTS do
            local ok, id = call(GetInventoryItemID, "player", slot)
            id = ok and plainNumber(id) or nil
            if id and id >= 1 then
                id = floor(id)
                local okInfo, name, _, itemQuality, itemLevel = call(getInfo, id)
                local _, icon = call(GetInventoryItemTexture, "player", slot)
                local qualityName, color = quality(okInfo and itemQuality or nil)
                local level = okInfo and count(itemLevel) or 0
                rows[#rows + 1] = {
                    slot = SLOTS[slot], slotId = slot, itemId = id,
                    name = okInfo and text(name, "Item " .. id) or ("Item " .. id),
                    icon = fileId(icon), quality = qualityName, color = color, itemLevel = level,
                }
                -- Shirt and tabard do not count towards the average, as in the character sheet.
                if slot ~= 4 and slot ~= 19 and level > 0 then
                    levels, counted = levels + level, counted + 1
                end
            end
        end
        local average
        local okAverage, _, equipped = call(GetAverageItemLevel)
        equipped = okAverage and plainNumber(equipped) or nil
        if equipped and equipped > 0 then
            average = floor(equipped + 0.5)
        elseif counted > 0 then
            average = floor(levels / counted + 0.5)
        end
        return { averageItemLevel = average or 0, rows = rows }
    end,
}

-- currencies --------------------------------------------------------------------------------

Queries.currencies = {
    events = { "CURRENCY_DISPLAY_UPDATE", "PLAYER_ENTERING_WORLD" },
    fetch = function()
        local api = C_CurrencyInfo
        if not api or not api.GetCurrencyListSize then return nil end
        local ok, total = call(api.GetCurrencyListSize)
        total = ok and plainNumber(total) or nil
        if not total then return nil end
        local rows, group = {}, nil
        -- What the currency tab shows; collapsed headers are not expanded.
        for index = 1, math.min(floor(total), 200) do
            local okInfo, info = call(api.GetCurrencyListInfo, index)
            info = okInfo and plain(info) or nil
            if type(info) == "table" then
                local name = text(info.name, nil)
                if plain(info.isHeader) == true then
                    group = name
                elseif name and #rows < MAX_ROWS then
                    local amount = count(info.quantity)
                    local cap = count(info.maxQuantity)
                    rows[#rows + 1] = {
                        currencyId = count(info.currencyID), name = name, group = group or "Other",
                        icon = fileId(info.iconFileID), count = amount, capped = cap > 0,
                        max = cap > 0 and cap or math.max(amount, 1),
                    }
                end
            end
        end
        return { rows = rows }
    end,
}

-- auras -------------------------------------------------------------------------------------

local AURA_UNITS = { player = true, target = true, pet = true, focus = true }

local function inCombat()
    local ok, locked = call(InCombatLockdown)
    return ok and plain(locked) == true
end

-- What each unit's auras looked like the last time the game showed them. In combat Forever
-- hides many auras (they read as nil, or without a name: FatCooldowns TRICKS.md section 2), and
-- a nil read then means "can't tell", not "gone". So in combat an aura seen before keeps its
-- row, name and icon until its known expiry passes; out of combat every read is the truth.
-- memory[unit .. filter] = { guid, order = { instance, ... }, byInstance = { [id] = entry } }
local auraMemory = {}

local function unitGuid(unit)
    local ok, guid = call(UnitGUID, unit)
    return ok and plainString(guid) or nil
end

-- Buffs first cast during a fight. The game may hide such a buff from every read, so it is
-- counted from the player's own cast instead (FatCooldowns TRICKS.md section 2):
-- UNIT_SPELLCAST_SUCCEEDED names the spell when its id is plain, and the buff's length is the
-- one the game showed last time, kept in SavedVariables so it survives a reload.
local sessionLengths = {}
local casts = {}     -- spell name -> { at, spellId, icon }
local sentTo = {}    -- spell name -> false when the cast went to someone else

local function auraLengths()
    local persistence = Addon.Persistence
    return persistence and persistence.auraLengths and persistence.auraLengths() or sessionLengths
end

local function learnLength(name, seconds)
    if type(name) ~= "string" or not seconds or seconds < 0 or seconds > 86400 then return end
    seconds = floor(seconds + 0.5)
    sessionLengths[name] = seconds
    local saved = auraLengths()
    if saved ~= sessionLengths and saved[name] ~= seconds then saved[name] = seconds end
end

local function spellInfo(id)
    local api = C_Spell
    if not (api and id) then return nil end
    local ok, info = call(api.GetSpellInfo, id)
    if not ok or type(plain(info)) ~= "table" then return nil end
    return text(info.name, nil), fileId(info.iconID)
end

local function onCastEvent(_, event, unit, a2, a3, a4)
    if plainString(unit) ~= "player" then return end
    if event == "UNIT_SPELLCAST_SENT" then        -- unit, target name, castGUID, spellID
        local name = spellInfo(plainNumber(a4))
        if not name then return end
        local target = plainString(a2)
        local _, me = call(UnitName, "player")
        me = plainString(me)
        -- Forever names read "Name Surname" in events but "Name" from UnitName: first words.
        local other = target and target ~= "" and me and target ~= me
            and string.match(target, "^[^%s%-]+") ~= me
        sentTo[name] = not other
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then   -- unit, castGUID, spellID
        local id = plainNumber(a3)
        local name, icon = spellInfo(id)
        if not name then return end
        local onMe = sentTo[name]
        sentTo[name] = nil
        if onMe == false then return end
        local _, now = call(GetTime)
        now = plainNumber(now)
        if now then casts[name] = { at = now, spellId = floor(id), icon = icon } end
    end
end

if type(CreateFrame) == "function" then
    local ok, frame = pcall(CreateFrame, "Frame")
    if ok and frame then
        for _, event in ipairs({ "UNIT_SPELLCAST_SENT", "UNIT_SPELLCAST_SUCCEEDED" }) do
            pcall(frame.RegisterEvent, frame, event)
        end
        frame:SetScript("OnEvent", onCastEvent)
    end
end

-- A buff cast during this fight with a known length that is still running, as an aura entry.
local function castEntry(name, now)
    local cast = casts[name]
    local length = auraLengths()[name] or sessionLengths[name]
    if not (cast and length and length > 0 and now) or cast.at + length <= now then return nil end
    return { name = name, icon = cast.icon, spellId = cast.spellId, stacks = 0, duration = length,
        expires = cast.at + length, cast = cast.spellId }
end

local function auraRow(unit, entry, now)
    local timed = entry.duration > 0 and entry.expires ~= nil and now ~= nil
    local remaining = timed and math.max(entry.expires - now, 0) or 0
    return {
        name = entry.name or "Aura", hidden = entry.name == nil, icon = entry.icon,
        spellId = entry.spellId, stacks = entry.stacks,
        timed = timed, remainingSeconds = floor(remaining),
        durationSeconds = timed and floor(entry.duration + 0.5) or 0,
        timer = entry.instance and ("aura:" .. unit .. ":" .. string.format("%d", entry.instance))
            or (entry.cast and ("cast:" .. string.format("%d", entry.cast))) or "",
    }
end

Queries.auras = {
    events = { "UNIT_AURA", "PLAYER_TARGET_CHANGED", "UNIT_PET", "PLAYER_ENTERING_WORLD",
        "PLAYER_REGEN_ENABLED", "PLAYER_REGEN_DISABLED", "UNIT_SPELLCAST_SUCCEEDED" },
    interval = 1,   -- remaining time counts down
    fetch = function(args)
        local unit = type(args) == "table" and plainString(args.unit) or "player"
        if not AURA_UNITS[unit] then unit = "player" end
        local harmful = type(args) == "table" and plainString(args.kind) == "harmful"
        local filter = harmful and "HARMFUL" or "HELPFUL"
        local api = C_UnitAuras
        if not api or not api.GetAuraDataByIndex then return nil end
        local _, now = call(GetTime)
        now = plainNumber(now)
        local combat = inCombat()
        local guid = unitGuid(unit)
        local memory = auraMemory[unit .. filter]
        if not memory or memory.guid ~= guid then
            memory = { guid = guid, order = {}, byInstance = {} }
            auraMemory[unit .. filter] = memory
        end
        local read = {}   -- this read, in order: entries
        for index = 1, 40 do
            local ok, aura = call(api.GetAuraDataByIndex, unit, index, filter)
            aura = ok and plain(aura) or nil
            if type(aura) == "table" then
                local instance = plainNumber(aura.auraInstanceID)
                local known = instance and memory.byInstance[instance]
                local duration = plainNumber(aura.duration)
                local expires = plainNumber(aura.expirationTime)
                local name = text(aura.name, nil)
                local entry = {
                    instance = instance,
                    name = name or (known and known.name),
                    icon = fileId(aura.icon) or (known and known.icon),
                    spellId = count(aura.spellId) ~= 0 and count(aura.spellId) or (known and known.spellId or 0),
                    stacks = count(aura.applications),
                    duration = duration or (known and known.duration) or 0,
                    expires = (expires and expires > 0) and expires or (known and known.expires),
                }
                read[#read + 1] = entry
            elseif not combat then
                break   -- out of combat a nil read is the end of the list
            end
        end
        local entries = read
        if combat then
            -- Keep what the game showed before and no longer shows, until it runs out.
            local present = {}
            for i = 1, #read do
                if read[i].instance then present[read[i].instance] = read[i] end
            end
            entries = {}
            for i = 1, #memory.order do
                local id = memory.order[i]
                local entry = present[id] or memory.byInstance[id]
                local lasting = entry.duration <= 0 or entry.expires == nil
                if present[id] or lasting or (now and entry.expires > now) then
                    entries[#entries + 1] = entry
                end
                present[id] = nil
            end
            for i = 1, #read do
                local id = read[i].instance
                if id == nil or present[id] then entries[#entries + 1] = read[i] end
            end
            -- Buffs on the player cast during this fight: a recast refreshes the row the game
            -- showed before; one the game hides entirely gets a row of its own.
            if unit == "player" and not harmful then
                local named = {}
                for i = 1, #entries do
                    if entries[i].name then named[entries[i].name] = entries[i] end
                end
                for name in pairs(casts) do
                    local fromCast = castEntry(name, now)
                    local shown = named[name]
                    if fromCast and shown then
                        if shown.duration > 0 and (shown.expires == nil or shown.expires < fromCast.expires) then
                            shown.expires = fromCast.expires
                        end
                    elseif fromCast then
                        entries[#entries + 1] = fromCast
                    end
                end
            end
        elseif unit == "player" and not harmful then
            for i = 1, #read do
                local entry = read[i]
                if entry.name and plainNumber(entry.duration) then learnLength(entry.name, entry.duration) end
            end
        end
        -- Remember what is known now, in the order shown.
        local order, byInstance = {}, {}
        for i = 1, #entries do
            local entry = entries[i]
            if entry.instance and entry.name and not byInstance[entry.instance] then
                order[#order + 1] = entry.instance
                byInstance[entry.instance] = entry
            end
        end
        memory.order, memory.byInstance = order, byInstance
        local rows = {}
        for i = 1, math.min(#entries, MAX_ROWS) do rows[i] = auraRow(unit, entries[i], now) end
        return { unit = unit, count = #rows, rows = rows }
    end,
}

-- The remembered aura behind a timer key, for a combat read that comes back empty.
local function rememberedAura(unit, instance)
    for _, filter in ipairs({ "HELPFUL", "HARMFUL" }) do
        local memory = auraMemory[unit .. filter]
        local entry = memory and memory.byInstance[instance]
        if entry then return entry end
    end
end

-- cooldowns ---------------------------------------------------------------------------------

local GLOBAL_COOLDOWN = 1.5

-- One spell's cooldown state from the plain flags. On the Forever client the times are secret
-- in combat but isActive and isOnGCD stay plain (FatCooldowns TRICKS.md section 1), so
-- "on cooldown" is isActive and not isOnGCD. Returns true, false, or nil when even the flags
-- are hidden; then the plain times, when readable.
local function cooldownState(spell)
    local api = C_Spell
    if not api then return nil end
    local ok, cd = call(api.GetSpellCooldown, spell)
    if not ok or type(cd) ~= "table" or plain(cd) == nil then return nil end
    local start, duration = plainNumber(cd.startTime), plainNumber(cd.duration)
    local active, onGCD = plain(cd.isActive), plain(cd.isOnGCD)
    if type(active) == "boolean" then
        return active and onGCD ~= true, start, duration
    end
    if start and duration then   -- a client without the flags: the times decide
        return duration > GLOBAL_COOLDOWN and start > 0, start, duration
    end
    return nil
end

-- Native timers -----------------------------------------------------------------------------
-- A query row carries a timer key (a plain string such as "cooldown:853"); the Timer component
-- hands it to the toolkit, which asks Timers.read for the game's own duration object and gives
-- that straight to a status bar (spec section 7). The object and its secret times never reach
-- a panel, a prop, a log or a query result.
--
-- read(key) -> state: { status = "running" | "ready" | "unknown", duration = object or nil,
--                       remaining = plain seconds or nil, total = plain seconds or nil,
--                       fill = true when the bar fills up as the timer runs (cooldowns) }
local Timers = {}
Addon.Timers = Timers

function Timers.read(key)
    if type(key) ~= "string" then return { status = "unknown" } end
    local spellId = tonumber(string.match(key, "^cooldown:(%d+)$") or "")
    if spellId then
        local active, start, duration = cooldownState(spellId)
        if active == nil then return { status = "unknown" } end
        if not active then return { status = "ready" } end
        local state = { status = "running", fill = true }
        local okDur, object = call(C_Spell and C_Spell.GetSpellCooldownDuration, spellId)
        -- The client's duration object is userdata (a table in the stubs); either goes on.
        local kind = type(object)
        if okDur and (kind == "userdata" or kind == "table") and not Addon.isSecret(object) then
            state.duration = object
        end
        local _, now = call(GetTime)
        now = plainNumber(now)
        if start and duration and now then
            state.remaining = math.max(start + duration - now, 0)
            state.total = duration
        end
        return state
    end
    local castId = tonumber(string.match(key, "^cast:(%d+)$") or "")
    if castId then
        local name = spellInfo(castId)
        local _, now = call(GetTime)
        local entry = name and castEntry(name, plainNumber(now))
        if not entry then return { status = "unknown" } end
        return { status = "running", fill = false, remaining = entry.expires - plainNumber(now),
            total = entry.duration }
    end
    local unit, instance = string.match(key, "^aura:(%a+):(%d+)$")
    instance = tonumber(instance or "")
    if unit and instance and AURA_UNITS[unit] then
        local api = C_UnitAuras
        if not api then return { status = "unknown" } end
        local okData, data = call(api.GetAuraDataByAuraInstanceID, unit, instance)
        data = okData and data or nil
        local length = type(data) == "table" and plainNumber(data.duration) or nil
        if length == 0 then return { status = "steady" } end   -- no duration: a lasting aura
        local state = { status = "running", fill = false }
        local okDur, object = call(api.GetAuraDuration, unit, instance)
        local kind = type(object)
        if okDur and (kind == "userdata" or kind == "table") and not Addon.isSecret(object) then
            state.duration = object
        end
        local expires = type(data) == "table" and plainNumber(data.expirationTime) or nil
        local _, now = call(GetTime)
        now = plainNumber(now)
        if not data and not state.duration and inCombat() then
            -- Hidden in combat: count down from what the game showed before.
            local known = rememberedAura(unit, instance)
            if known and known.duration <= 0 then return { status = "steady" } end
            if known and known.expires then length, expires = known.duration, known.expires end
        end
        if length and expires and now then
            state.remaining = math.max(expires - now, 0)
            state.total = length
        end
        if not state.duration and not state.remaining then return { status = "unknown" } end
        return state
    end
    return { status = "unknown" }
end

-- Unit bars: "health:party1" or "power:player". The game's values, secret or not, go straight
-- to StatusBar:SetMinMaxValues and SetValue, which take secrets (FatCooldowns TRICKS.md).
--
-- readUnit(key) -> { status = "known", value, max } (either may be secret) or
--                  { status = "unknown" } for a bad key or a unit that is not there.
local UNIT_KINDS = { health = true, power = true }

local function validUnit(unit)
    if type(unit) ~= "string" then return false end
    if unit == "player" or unit == "target" or unit == "pet" or unit == "focus" then return true end
    local party = tonumber(string.match(unit, "^party(%d)$") or "")
    if party then return party >= 1 and party <= 4 end
    local raid = tonumber(string.match(unit, "^raid(%d%d?)$") or "")
    return raid ~= nil and raid >= 1 and raid <= 40
end

Timers.validUnit = validUnit

function Timers.readUnit(key)
    if type(key) ~= "string" then return { status = "unknown" } end
    local kind, unit = string.match(key, "^(%a+):(%w+)$")
    if not (kind and UNIT_KINDS[kind] and validUnit(unit)) then return { status = "unknown" } end
    local okExists, exists = call(UnitExists, unit)
    if okExists and plain(exists) == false then return { status = "unknown" } end
    local okValue, value, okMax, max
    if kind == "health" then
        okValue, value = call(UnitHealth, unit)
        okMax, max = call(UnitHealthMax, unit)
    else
        okValue, value = call(UnitPower, unit)
        okMax, max = call(UnitPowerMax, unit)
    end
    if not (okValue and okMax) or value == nil or max == nil then return { status = "unknown" } end
    return { status = "known", value = value, max = max }
end

Queries.cooldowns = {
    events = { "SPELL_UPDATE_COOLDOWN", "SPELLS_CHANGED", "PLAYER_ENTERING_WORLD" },
    interval = 1,
    fetch = function(args)
        local spells = type(args) == "table" and args.spells or nil
        if type(spells) ~= "table" then return { rows = {} } end
        local api = C_Spell
        if not api then return nil end
        local rows = {}
        for i = 1, math.min(#spells, 12) do
            local asked = plainString(spells[i])
            if asked and asked ~= "" then
                local okInfo, info = call(api.GetSpellInfo, asked)
                info = okInfo and plain(info) or nil
                local row = { name = text(asked, "Spell"), known = false, hidden = false,
                    ready = false, timer = "" }
                if type(info) == "table" then
                    row.known = true
                    row.name = text(info.name, row.name)
                    row.icon = fileId(info.iconID)
                    row.spellId = count(info.spellID)
                    local active = cooldownState(row.spellId > 0 and row.spellId or asked)
                    if active == nil then
                        row.hidden = true   -- even the flags are hidden: neither ready nor not
                    else
                        row.ready = not active
                    end
                    if row.spellId > 0 then row.timer = "cooldown:" .. row.spellId end
                end
                rows[#rows + 1] = row
            end
        end
        return { rows = rows }
    end,
}

-- group -------------------------------------------------------------------------------------

local function memberRow(unit)
    local okName, name = call(UnitName, unit)
    name = okName and text(name, nil) or nil
    if not name then return nil end
    local _, class = call(UnitClass, unit)
    local _, level = call(UnitLevel, unit)
    local _, online = call(UnitIsConnected, unit)
    local _, dead = call(UnitIsDeadOrGhost, unit)
    local _, role = call(UnitGroupRolesAssigned, unit)
    role = plainString(role)
    -- Health is not a field: the client hides it in combat. UnitBar(label, row.unit, "health")
    -- hands the game's own values to the bar instead.
    return {
        name = name, unit = unit, class = text(class, "Unknown"), level = count(level),
        online = plain(online) ~= false, dead = plain(dead) == true,
        role = (role == "TANK" and "tank") or (role == "HEALER" and "healer")
            or (role == "DAMAGER" and "damage") or "none",
    }
end

Queries.group = {
    events = { "GROUP_ROSTER_UPDATE", "UNIT_HEALTH", "UNIT_CONNECTION", "PLAYER_ENTERING_WORLD" },
    fetch = function()
        local _, inRaid = call(IsInRaid)
        local _, inGroup = call(IsInGroup)
        inRaid, inGroup = plain(inRaid) == true, plain(inGroup) == true
        local rows = {}
        if inRaid then
            local _, members = call(GetNumGroupMembers)
            for i = 1, math.min(floor(plainNumber(members) or 0), 40) do
                local row = memberRow("raid" .. i)
                if row then rows[#rows + 1] = row end
            end
        else
            rows[1] = memberRow("player")
            if inGroup then
                for i = 1, 4 do
                    local row = memberRow("party" .. i)
                    if row then rows[#rows + 1] = row end
                end
            end
        end
        return { inGroup = inGroup or inRaid, inRaid = inRaid, count = #rows, rows = rows }
    end,
}

-- lockouts ----------------------------------------------------------------------------------

local askedForLockouts = false

Queries.lockouts = {
    events = { "UPDATE_INSTANCE_INFO", "PLAYER_ENTERING_WORLD" },
    interval = 60,
    fetch = function()
        if type(GetNumSavedInstances) ~= "function" then return nil end
        if not askedForLockouts then
            -- The list is filled from the server; ask once (the answer fires UPDATE_INSTANCE_INFO).
            askedForLockouts = true
            call(RequestRaidInfo)
        end
        local ok, total = call(GetNumSavedInstances)
        total = ok and plainNumber(total) or nil
        if not total then return nil end
        local rows = {}
        for index = 1, math.min(floor(total), MAX_ROWS) do
            local okInfo, name, _, reset, _, locked, extended, _, isRaid, maxPlayers, difficultyName,
                numEncounters, encounterProgress = call(GetSavedInstanceInfo, index)
            if okInfo and text(name, nil) then
                rows[#rows + 1] = {
                    name = text(name, "Instance"), difficulty = text(difficultyName, ""),
                    raid = plain(isRaid) == true, players = count(maxPlayers),
                    locked = plain(locked) == true, extended = plain(extended) == true,
                    resetSeconds = count(reset), bossesKilled = count(encounterProgress),
                    bossesTotal = atLeastOne(numEncounters),
                }
            end
        end
        return { count = #rows, rows = rows }
    end,
}

-- location ----------------------------------------------------------------------------------

Queries.location = {
    events = { "ZONE_CHANGED", "ZONE_CHANGED_NEW_AREA", "ZONE_CHANGED_INDOORS",
        "PLAYER_ENTERING_WORLD" },
    interval = 1,   -- coordinates move without an event
    fetch = function()
        local _, zone = call(GetRealZoneText)
        local _, subZone = call(GetSubZoneText)
        local x, y, hasPosition = 0, 0, false
        local map = C_Map
        if map and map.GetBestMapForUnit then
            local okMap, mapId = call(map.GetBestMapForUnit, "player")
            mapId = okMap and plainNumber(mapId) or nil
            if mapId then
                local okPos, position = call(map.GetPlayerMapPosition, mapId, "player")
                position = okPos and plain(position) or nil
                if type(position) == "table" and type(position.GetXY) == "function" then
                    local okXY, px, py = pcall(position.GetXY, position)
                    px, py = okXY and plainNumber(px) or nil, okXY and plainNumber(py) or nil
                    if px and py then
                        x, y, hasPosition = floor(px * 1000 + 0.5) / 10, floor(py * 1000 + 0.5) / 10, true
                    end
                end
            end
        end
        local _, resting = call(IsResting)
        return { zone = text(zone, "Unknown"), subZone = text(subZone, ""), x = x, y = y,
            hasPosition = hasPosition, resting = plain(resting) == true }
    end,
}

-- time --------------------------------------------------------------------------------------

Queries.time = {
    events = { "PLAYER_ENTERING_WORLD" },
    interval = 1,
    fetch = function()
        local _, hours, minutes = call(GetGameTime)
        hours, minutes = plainNumber(hours), plainNumber(minutes)
        local okDaily, daily = call(C_DateAndTime and C_DateAndTime.GetSecondsUntilDailyReset)
        local okWeekly, weekly = call(C_DateAndTime and C_DateAndTime.GetSecondsUntilWeeklyReset)
        if not okDaily then okDaily, daily = call(GetQuestResetTime) end
        local okLocal, localText = pcall(date, "%H:%M")
        return {
            serverTime = hours and minutes and string.format("%02d:%02d", floor(hours), floor(minutes)) or "",
            localTime = okLocal and text(localText, "") or "",
            dailyResetSeconds = okDaily and count(daily) or 0,
            weeklyResetSeconds = okWeekly and count(weekly) or 0,
        }
    end,
}

-- stats -------------------------------------------------------------------------------------

local STAT_NAMES = { "strength", "agility", "stamina", "intellect", "spirit" }

local function percent2(value)
    local n = plainNumber(value)
    if not n then return 0 end
    return floor(n * 100 + 0.5) / 100
end

Queries.stats = {
    events = { "UNIT_STATS", "UNIT_ATTACK_POWER", "UNIT_RESISTANCES", "PLAYER_EQUIPMENT_CHANGED",
        "PLAYER_LEVEL_UP", "PLAYER_ENTERING_WORLD" },
    -- Health and power are not fields: UnitBar(label, "player", "health") shows them, also in
    -- combat. When the client hides a stat the whole result is unknown, so the panel keeps the
    -- last one it had instead of showing a wrong 0.
    fetch = function()
        local result = {}
        for index = 1, #STAT_NAMES do
            local _, _, effective = call(UnitStat, "player", index)
            if Addon.isSecret(effective) then return nil end
            result[STAT_NAMES[index]] = count(effective)
        end
        local _, _, armor = call(UnitArmor, "player")
        local _, base, positive, negative = call(UnitAttackPower, "player")
        if Addon.isSecret(armor) or Addon.isSecret(base) then return nil end
        result.armor = count(armor)
        result.attackPower = count(base) + count(positive) + (plainNumber(negative) and floor(negative) or 0)
        local _, crit = call(GetCritChance)
        local _, spellCrit = call(GetSpellCritChance, 2)
        local _, dodge = call(GetDodgeChance)
        result.critChance, result.spellCritChance = percent2(crit), percent2(spellCrit)
        result.dodgeChance = percent2(dodge)
        return result
    end,
}

-- pvp ---------------------------------------------------------------------------------------

local HONOR_CURRENCY = 1792

Queries.pvp = {
    events = { "PLAYER_PVP_KILLS_CHANGED", "PLAYER_PVP_RANK_CHANGED", "CURRENCY_DISPLAY_UPDATE",
        "PLAYER_ENTERING_WORLD" },
    fetch = function()
        local _, lifetime = call(GetPVPLifetimeStats)
        local _, session = call(GetPVPSessionStats)
        local honor, honorMax = 0, 1
        local api = C_CurrencyInfo
        if api and api.GetCurrencyInfo then
            local ok, info = call(api.GetCurrencyInfo, HONOR_CURRENCY)
            info = ok and plain(info) or nil
            if type(info) == "table" then
                honor = count(info.quantity)
                honorMax = atLeastOne(info.maxQuantity)
            end
        end
        return { honorableKills = count(lifetime), sessionKills = count(session), honor = honor,
            honorMax = honorMax }
    end,
}

-- friends -----------------------------------------------------------------------------------

local askedForRoster = nil

local function byOnlineThenName(a, b)
    if a.online ~= b.online then return a.online end
    return a.name < b.name
end

Queries.friends = {
    events = { "FRIENDLIST_UPDATE", "GUILD_ROSTER_UPDATE", "PLAYER_ENTERING_WORLD" },
    interval = 30,
    fetch = function(args)
        local list = type(args) == "table" and plainString(args.list) or "friends"
        local rows = {}
        if list == "guild" then
            -- The roster comes from the server; ask at most once a minute (the answer fires
            -- GUILD_ROSTER_UPDATE, which runs this again).
            local _, now = call(GetTime)
            now = plainNumber(now) or 0
            if not askedForRoster or now - askedForRoster > 60 then
                askedForRoster = now
                call(C_GuildInfo and C_GuildInfo.GuildRoster)
            end
            local _, total = call(GetNumGuildMembers)
            for index = 1, math.min(floor(plainNumber(total) or 0), 1000) do
                local ok, name, rank, _, level, class, zone, _, _, online = call(GetGuildRosterInfo, index)
                name = ok and text(name, nil) or nil
                if name then
                    rows[#rows + 1] = { name = name, level = count(level), class = text(class, "Unknown"),
                        zone = text(zone, ""), online = plain(online) == true, rank = text(rank, "") }
                end
            end
        else
            list = "friends"
            local api = C_FriendList
            if not api or not api.GetNumFriends then return nil end
            local _, total = call(api.GetNumFriends)
            for index = 1, math.min(floor(plainNumber(total) or 0), 100) do
                local ok, info = call(api.GetFriendInfoByIndex, index)
                info = ok and plain(info) or nil
                if type(info) == "table" and text(info.name, nil) then
                    rows[#rows + 1] = { name = text(info.name, "Friend"), level = count(info.level),
                        class = text(info.className, "Unknown"), zone = text(info.area, ""),
                        online = plain(info.connected) == true, rank = "" }
                end
            end
        end
        table.sort(rows, byOnlineThenName)
        local online = 0
        for i = 1, #rows do if rows[i].online then online = online + 1 end end
        local shown = {}
        for i = 1, math.min(#rows, MAX_ROWS) do shown[i] = rows[i] end
        return { list = list, online = online, total = #rows, rows = shown }
    end,
}

-- pet ---------------------------------------------------------------------------------------

Queries.pet = {
    events = { "UNIT_PET", "UNIT_PET_EXPERIENCE", "UNIT_HAPPINESS", "UNIT_LEVEL",
        "PLAYER_ENTERING_WORLD" },
    fetch = function()
        local _, name = call(UnitName, "pet")
        name = text(name, nil)
        if not name then
            return { active = false, name = "", level = 0, xp = 0, xpMax = 1 }
        end
        local _, level = call(UnitLevel, "pet")
        local _, xp, xpMax = call(GetPetExperience)
        return { active = true, name = name, level = count(level), xp = count(xp),
            xpMax = atLeastOne(xpMax) }
    end,
}

-- mail --------------------------------------------------------------------------------------

Queries.mail = {
    events = { "UPDATE_PENDING_MAIL", "MAIL_INBOX_UPDATE", "PLAYER_ENTERING_WORLD" },
    fetch = function()
        local _, hasNew = call(HasNewMail)
        local packed = { call(GetLatestThreeSenders) }
        local senders = {}
        if packed[1] then
            for i = 2, 4 do
                local sender = text(packed[i], nil)
                if sender then senders[#senders + 1] = sender end
            end
        end
        return { hasNew = plain(hasNew) == true, senders = senders }
    end,
}
