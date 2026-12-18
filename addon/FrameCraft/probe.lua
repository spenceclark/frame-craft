-- /framecraft probe: record which game API this client has, for writing the data queries.
--
-- Read only. It looks functions up, asks whether events exist, calls a short list of
-- read-only getters and, when Blizzard's API documentation addon is available, copies the
-- names of every documented function and event. Everything goes into the FrameCraftProbe
-- saved variable, which the game writes to disk on /reload or logout. Nothing reads it back:
-- the file is for the developer (docs/design: live game data queries).
--
-- Every value read from the game passes the secret guard first; a secret is recorded as the
-- string "<secret>" and never compared, converted or stored.
local _, ns = ...
local Addon = ns.FrameCraft.Addon

local Probe = {}
Addon.Probe = Probe

Probe.VERSION = 1
local MAX_DOC_ENTRIES = 40000
local MAX_KEYS = 40
local MAX_DEPTH = 3
local MAX_STRING = 200

local isSecret = Addon.isSecret
local sort, concat = table.sort, table.concat

-- Global functions and namespaces the queries may use, in classic and modern variants.
-- Dotted names are looked up inside their namespace table.
local CANDIDATES = {
    -- player
    "UnitName", "UnitLevel", "UnitClass", "UnitRace", "UnitXP", "UnitXPMax", "GetXPExhaustion",
    "GetGuildInfo", "IsResting", "UnitHealth", "UnitHealthMax", "UnitPower", "UnitPowerMax",
    -- money, bags, items
    "GetMoney", "GetCoinTextureString", "GetContainerNumSlots", "GetContainerNumFreeSlots",
    "GetContainerItemInfo", "GetBagName", "C_Container.GetContainerNumSlots",
    "C_Container.GetContainerNumFreeSlots", "C_Container.GetContainerItemInfo",
    "GetItemCount", "GetItemInfo", "GetItemIcon", "GetItemInfoInstant", "C_Item.GetItemCount",
    "C_Item.GetItemInfo", "C_Item.GetItemIconByID", "C_Item.GetItemNameByID",
    -- professions and skills
    "GetProfessions", "GetProfessionInfo", "GetNumSkillLines", "GetSkillLineInfo",
    "ExpandSkillHeader", "GetTradeSkillLine", "C_TradeSkillUI.GetProfessionInfoBySkillLineID",
    "C_TradeSkillUI.GetAllProfessionTradeSkillLines", "C_TradeSkillUI.GetBaseProfessionInfo",
    "C_TradeSkillUI.GetChildProfessionInfos", "C_SpellBook.GetSkillLineIndexByID",
    -- reputation
    "GetNumFactions", "GetFactionInfo", "GetFactionInfoByID", "GetWatchedFactionInfo",
    "ExpandFactionHeader", "C_Reputation.GetNumFactions", "C_Reputation.GetFactionDataByIndex",
    "C_Reputation.GetFactionDataByID", "C_Reputation.GetWatchedFactionData",
    "C_Reputation.ExpandFactionHeader", "C_MajorFactions.GetMajorFactionData",
    -- quests
    "GetNumQuestLogEntries", "GetQuestLogTitle", "GetQuestLogLeaderBoard",
    "GetNumQuestLeaderBoards", "SelectQuestLogEntry", "C_QuestLog.GetNumQuestLogEntries",
    "C_QuestLog.GetInfo", "C_QuestLog.GetQuestObjectives", "C_QuestLog.IsComplete",
    "C_QuestLog.GetTitleForQuestID",
    -- equipment and durability
    "GetInventoryItemDurability", "GetInventoryItemID", "GetInventoryItemLink",
    "GetInventoryItemTexture", "GetInventorySlotInfo", "GetAverageItemLevel",
    "C_Item.GetCurrentItemLevel", "GetDetailedItemLevelInfo",
    -- currencies
    "GetCurrencyListSize", "GetCurrencyListInfo", "GetCurrencyInfo", "GetHonorCurrency",
    "GetArenaCurrency", "C_CurrencyInfo.GetCurrencyListSize", "C_CurrencyInfo.GetCurrencyListInfo",
    "C_CurrencyInfo.GetCurrencyInfo", "C_CurrencyInfo.ExpandCurrencyList",
    -- auras and cooldowns
    "UnitAura", "UnitBuff", "UnitDebuff", "C_UnitAuras.GetAuraDataByIndex",
    "C_UnitAuras.GetBuffDataByIndex", "GetSpellCooldown", "GetSpellInfo", "GetSpellTexture",
    "C_Spell.GetSpellCooldown", "C_Spell.GetSpellInfo", "C_Spell.GetSpellTexture",
    "GetItemCooldown", "C_Container.GetItemCooldown", "C_Item.GetItemCooldown",
    -- group
    "GetNumGroupMembers", "GetNumRaidMembers", "GetNumPartyMembers", "IsInRaid", "IsInGroup",
    "UnitIsConnected", "UnitIsDeadOrGhost", "GetRaidRosterInfo", "UnitGroupRolesAssigned",
    -- lockouts
    "GetNumSavedInstances", "GetSavedInstanceInfo", "RequestRaidInfo",
    -- location and time
    "GetZoneText", "GetSubZoneText", "GetRealZoneText", "GetMinimapZoneText",
    "C_Map.GetBestMapForUnit", "C_Map.GetPlayerMapPosition", "C_Map.GetMapInfo",
    "GetPlayerMapPosition", "GetServerTime", "GetGameTime", "GetQuestResetTime",
    "C_DateAndTime.GetSecondsUntilDailyReset", "C_DateAndTime.GetSecondsUntilWeeklyReset",
    "C_DateAndTime.GetCurrentCalendarTime",
    -- stats and pvp
    "UnitStat", "UnitArmor", "UnitAttackPower", "GetCritChance", "GetSpellCritChance",
    "GetDodgeChance", "GetPVPLifetimeStats", "GetPVPSessionStats", "UnitHonor",
    "GetPVPRankInfo", "UnitPVPRank",
    -- friends, guild, pet, mail
    "C_FriendList.GetNumFriends", "C_FriendList.GetFriendInfoByIndex", "GetNumFriends",
    "GetFriendInfo", "GetNumGuildMembers", "GetGuildRosterInfo", "GuildRoster",
    "C_GuildInfo.GuildRoster", "GetPetExperience", "GetPetHappiness", "HasPetUI",
    "HasNewMail", "GetLatestThreeSenders",
    -- platform
    "issecretvalue", "GetBuildInfo", "GetLocale", "LoadAddOn", "IsAddOnLoaded",
    "C_AddOns.LoadAddOn", "C_AddOns.IsAddOnLoaded", "C_EventUtils.IsEventValid",
    "InCombatLockdown", "C_Timer.After", "C_Timer.NewTicker", "GetTime", "time", "date",
}

local EVENTS = {
    "PLAYER_XP_UPDATE", "PLAYER_LEVEL_UP", "UPDATE_EXHAUSTION", "PLAYER_GUILD_UPDATE",
    "PLAYER_MONEY", "BAG_UPDATE", "BAG_UPDATE_DELAYED", "GET_ITEM_INFO_RECEIVED",
    "ITEM_DATA_LOAD_RESULT", "SKILL_LINES_CHANGED", "TRADE_SKILL_UPDATE",
    "TRADE_SKILL_LIST_UPDATE", "UPDATE_FACTION", "MAJOR_FACTION_RENOWN_LEVEL_CHANGED",
    "QUEST_LOG_UPDATE", "QUEST_WATCH_UPDATE", "UNIT_QUEST_LOG_CHANGED",
    "UPDATE_INVENTORY_DURABILITY", "PLAYER_EQUIPMENT_CHANGED", "CURRENCY_DISPLAY_UPDATE",
    "UNIT_AURA", "SPELL_UPDATE_COOLDOWN", "BAG_UPDATE_COOLDOWN", "GROUP_ROSTER_UPDATE",
    "UNIT_HEALTH", "UNIT_HEALTH_FREQUENT", "UPDATE_INSTANCE_INFO", "ZONE_CHANGED",
    "ZONE_CHANGED_NEW_AREA", "ZONE_CHANGED_INDOORS", "UNIT_STATS", "UNIT_ATTACK_POWER",
    "UNIT_RESISTANCES", "PLAYER_PVP_KILLS_CHANGED", "HONOR_CURRENCY_UPDATE",
    "PLAYER_PVP_RANK_CHANGED", "FRIENDLIST_UPDATE", "GUILD_ROSTER_UPDATE", "UNIT_PET",
    "UNIT_HAPPINESS", "UNIT_PET_EXPERIENCE", "UPDATE_PENDING_MAIL",
}

-- Global function names containing one of these words are listed too, to catch variants
-- this file does not know about.
local KEYWORDS = {
    "Skill", "Profession", "TradeSkill", "Faction", "Reputation", "Quest", "Currency",
    "Durability", "Honor", "PVP", "SavedInstance", "Aura", "Cooldown", "Pet", "Mail",
    "Container", "Inventory", "XP", "Exhaustion",
}

local function resolve(name)
    local value = _G
    for part in string.gmatch(name, "[^%.]+") do
        if type(value) ~= "table" then return nil end
        value = value[part]
    end
    return value
end

-- A copy made only of plain data, small enough for a saved variable.
local function copy(value, depth)
    if isSecret(value) then return "<secret>" end
    local kind = type(value)
    if kind == "number" then
        if value ~= value or value == math.huge or value == -math.huge then return tostring(value) end
        return value
    elseif kind == "boolean" then
        return value
    elseif kind == "string" then
        if #value > MAX_STRING then return string.sub(value, 1, MAX_STRING) .. "..." end
        return value
    elseif kind == "table" then
        if depth >= MAX_DEPTH then return "<table>" end
        local out, keys = {}, {}
        for key in pairs(value) do
            local keyKind = type(key)
            if not isSecret(key) and (keyKind == "string" or keyKind == "number") then
                keys[#keys + 1] = key
            end
        end
        sort(keys, function(a, b)
            if type(a) == type(b) then return a < b end
            return type(a) == "number"
        end)
        for i = 1, #keys do
            if i > MAX_KEYS then out["<more>"] = #keys - MAX_KEYS break end
            local item = copy(value[keys[i]], depth + 1)
            if item ~= nil then out[keys[i]] = item end
        end
        return out
    elseif kind == "nil" then
        return nil
    end
    return "<" .. kind .. ">"
end

local function pack(...)
    return { n = select("#", ...), ... }
end

-- Call a getter by name with fixed arguments and keep what it returned.
local function sample(result, name, ...)
    local fn = resolve(name)
    local label = name
    local argc = select("#", ...)
    if argc > 0 then
        local parts = {}
        for i = 1, argc do parts[i] = tostring((select(i, ...))) end
        label = name .. "(" .. concat(parts, ",") .. ")"
    end
    if type(fn) ~= "function" then
        result.samples[label] = "<missing>"
        return nil
    end
    local returned = pack(pcall(fn, ...))
    if not returned[1] then
        result.samples[label] = { error = copy(returned[2], 0) }
        return nil
    end
    local values = {}
    for i = 2, returned.n do values[i - 1] = copy(returned[i], 1) end
    values.n = returned.n - 1
    result.samples[label] = values
    local first = returned[2]
    if isSecret(first) then return nil end
    return first, returned[3]
end

local function count(n, cap)
    if type(n) ~= "number" or isSecret(n) or n ~= n then return 0 end
    if n > cap then return cap end
    return math.floor(n)
end

local function takeSamples(result)
    sample(result, "GetBuildInfo")
    sample(result, "UnitLevel", "player")
    sample(result, "UnitClass", "player")
    sample(result, "UnitXP", "player")
    sample(result, "UnitXPMax", "player")
    sample(result, "GetXPExhaustion")
    sample(result, "GetMoney")

    sample(result, "GetProfessions")
    local indices = result.samples["GetProfessions"]
    if type(indices) == "table" then
        for i = 1, 5 do        -- primary 1, primary 2, archaeology, fishing, cooking
            if type(indices[i]) == "number" then sample(result, "GetProfessionInfo", indices[i]) end
        end
    end
    local skills = count(sample(result, "GetNumSkillLines"), 40)
    for i = 1, skills do sample(result, "GetSkillLineInfo", i) end

    local factions = count(sample(result, "GetNumFactions"), 12)
    for i = 1, factions do sample(result, "GetFactionInfo", i) end
    factions = count(sample(result, "C_Reputation.GetNumFactions"), 12)
    for i = 1, factions do sample(result, "C_Reputation.GetFactionDataByIndex", i) end
    sample(result, "GetWatchedFactionInfo")

    local quests = count(sample(result, "GetNumQuestLogEntries"), 6)
    for i = 1, quests do sample(result, "GetQuestLogTitle", i) end
    quests = count(sample(result, "C_QuestLog.GetNumQuestLogEntries"), 6)
    for i = 1, quests do sample(result, "C_QuestLog.GetInfo", i) end

    for slot = 1, 19 do sample(result, "GetInventoryItemDurability", slot) end
    for bag = 0, 4 do
        sample(result, "C_Container.GetContainerNumSlots", bag)
        sample(result, "GetContainerNumSlots", bag)
    end

    local currencies = count(sample(result, "GetCurrencyListSize"), 6)
    for i = 1, currencies do sample(result, "GetCurrencyListInfo", i) end
    currencies = count(sample(result, "C_CurrencyInfo.GetCurrencyListSize"), 6)
    for i = 1, currencies do sample(result, "C_CurrencyInfo.GetCurrencyListInfo", i) end
    sample(result, "GetHonorCurrency")

    local saved = count(sample(result, "GetNumSavedInstances"), 3)
    for i = 1, saved do sample(result, "GetSavedInstanceInfo", i) end

    sample(result, "UnitAura", "player", 1)
    sample(result, "C_UnitAuras.GetAuraDataByIndex", "player", 1, "HELPFUL")
    local map = sample(result, "C_Map.GetBestMapForUnit", "player")
    if type(map) == "number" then sample(result, "C_Map.GetPlayerMapPosition", map, "player") end
    sample(result, "GetZoneText")
    sample(result, "GetServerTime")
    sample(result, "GetQuestResetTime")
    sample(result, "C_DateAndTime.GetSecondsUntilDailyReset")
    sample(result, "C_DateAndTime.GetSecondsUntilWeeklyReset")
    sample(result, "UnitStat", "player", 1)
    sample(result, "UnitArmor", "player")
    sample(result, "GetPVPLifetimeStats")
    sample(result, "UnitPVPRank", "player")
    sample(result, "HasNewMail")
    sample(result, "GetPetHappiness")
end

local function checkGlobals(result)
    for i = 1, #CANDIDATES do
        local name = CANDIDATES[i]
        local value = resolve(name)
        if value == nil then
            result.missing[#result.missing + 1] = name
        else
            result.found[name] = type(value)
        end
    end
end

local function eventExists(frame, name)
    local isValid = resolve("C_EventUtils.IsEventValid")
    if type(isValid) == "function" then
        local ok, valid = pcall(isValid, name)
        if ok and not isSecret(valid) then return valid == true, "IsEventValid" end
    end
    local ok = pcall(frame.RegisterEvent, frame, name)
    if ok then frame:UnregisterEvent(name) end
    return ok, "RegisterEvent"
end

local function checkEvents(result)
    local frame = CreateFrame("Frame")
    -- How existence was decided, so a client whose RegisterEvent accepts anything can be told
    -- apart (then every event reads as known; cross-check with the documented events).
    local _, method = eventExists(frame, "PLAYER_LOGIN")
    result.events.method = method
    for i = 1, #EVENTS do
        local name = EVENTS[i]
        if eventExists(frame, name) then
            result.events.known[#result.events.known + 1] = name
        else
            result.events.unknown[#result.events.unknown + 1] = name
        end
    end
end

-- Every C_ namespace with its function names, and global functions that match a keyword.
local function scanGlobals(result)
    local matches = {}
    for key, value in pairs(_G) do
        if type(key) == "string" then
            if string.sub(key, 1, 2) == "C_" and type(value) == "table" then
                local names = {}
                for name, fn in pairs(value) do
                    if type(name) == "string" and type(fn) == "function" then
                        names[#names + 1] = name
                    end
                end
                sort(names)
                result.namespaces[key] = concat(names, ",")
            elseif type(value) == "function" then
                for i = 1, #KEYWORDS do
                    if string.find(key, KEYWORDS[i], 1, true) then
                        matches[#matches + 1] = key
                        break
                    end
                end
            end
        end
    end
    sort(matches)
    result.keywordGlobals = matches
end

local function loadAddOn(name)
    local load = resolve("C_AddOns.LoadAddOn") or resolve("LoadAddOn")
    if type(load) ~= "function" then return false end
    local ok, loaded = pcall(load, name)
    return ok and loaded == true
end

local function describeField(field)
    if type(field) ~= "table" then return "?" end
    local text = tostring(field.Name or "?") .. ":" .. tostring(field.Type or "?")
    if field.Nilable then text = text .. "?" end
    return text
end

local function describeFields(list)
    local parts = {}
    if type(list) == "table" then
        for i = 1, #list do parts[i] = describeField(list[i]) end
    end
    return concat(parts, ",")
end

-- Blizzard's documentation (what /api browses): one line per function and event.
local function dumpDocs(result)
    local docs = result.docs
    -- Always try: the table can exist before the generated systems are loaded.
    docs.loaded = { basic = loadAddOn("Blizzard_APIDocumentationBasic"),
        generated = loadAddOn("Blizzard_APIDocumentationGenerated"),
        legacy = loadAddOn("Blizzard_APIDocumentation") }
    local api = _G.APIDocumentation
    if type(api) ~= "table" or type(api.systems) ~= "table" or #api.systems == 0 then
        docs.available = false
        return
    end
    docs.available = true
    docs.systems = #api.systems
    local functions, events, tables, total = {}, {}, {}, 0
    for i = 1, #api.systems do
        local system = api.systems[i]
        if type(system) == "table" then
            local prefix = type(system.Namespace) == "string" and (system.Namespace .. ".") or ""
            local list = type(system.Functions) == "table" and system.Functions or {}
            for j = 1, #list do
                local fn = list[j]
                if total >= MAX_DOC_ENTRIES then break end
                if type(fn) == "table" and type(fn.Name) == "string" then
                    total = total + 1
                    functions[#functions + 1] = prefix .. fn.Name .. "(" .. describeFields(fn.Arguments)
                        .. ") > " .. describeFields(fn.Returns)
                end
            end
            local evs = type(system.Events) == "table" and system.Events or {}
            for j = 1, #evs do
                local ev = evs[j]
                if total >= MAX_DOC_ENTRIES then break end
                if type(ev) == "table" and type(ev.LiteralName) == "string" then
                    total = total + 1
                    events[#events + 1] = ev.LiteralName .. "(" .. describeFields(ev.Payload) .. ")"
                end
            end
            -- Structures and enumerations, so a return such as info:ProfessionInfo is readable.
            local tbls = type(system.Tables) == "table" and system.Tables or {}
            for j = 1, #tbls do
                local t = tbls[j]
                if total >= MAX_DOC_ENTRIES then break end
                if type(t) == "table" and type(t.Name) == "string" then
                    total = total + 1
                    tables[#tables + 1] = prefix .. t.Name .. " " .. tostring(t.Type or "?") .. " {"
                        .. describeFields(t.Fields) .. "}"
                end
            end
        end
    end
    sort(functions)
    sort(events)
    sort(tables)
    docs.functions = functions
    docs.events = events
    docs.tables = tables
    docs.truncated = total >= MAX_DOC_ENTRIES
end

local function step(result, name, fn)
    local ok, err = pcall(fn, result)
    if not ok then result.errors[#result.errors + 1] = name .. ": " .. tostring(copy(err, 0)) end
end

-- Run the probe. Returns the record it saved and a one-line summary.
function Probe.run()
    local combat = resolve("InCombatLockdown")
    if type(combat) == "function" then
        local ok, inCombat = pcall(combat)
        if ok and inCombat == true then return nil, "the probe does not run in combat; try again after the fight" end
    end
    local result = {
        version = Probe.VERSION, addonVersion = Addon.VERSION,
        takenAt = type(time) == "function" and time() or nil,
        found = {}, missing = {}, events = { known = {}, unknown = {} },
        namespaces = {}, keywordGlobals = {}, samples = {}, docs = {}, errors = {},
    }
    step(result, "globals", checkGlobals)
    step(result, "events", checkEvents)
    step(result, "scan", scanGlobals)
    step(result, "samples", takeSamples)
    step(result, "docs", dumpDocs)
    FrameCraftProbe = result

    local namespaces = 0
    for _ in pairs(result.namespaces) do namespaces = namespaces + 1 end
    local docs = result.docs.available
        and (Addon.formatInt(#result.docs.functions) .. " documented functions")
        or "no API documentation"
    local summary = "probe saved: " .. Addon.formatInt(#CANDIDATES - #result.missing) .. " of "
        .. Addon.formatInt(#CANDIDATES) .. " candidate functions, "
        .. Addon.formatInt(#result.events.known) .. " of " .. Addon.formatInt(#EVENTS)
        .. " events, " .. Addon.formatInt(namespaces) .. " C_ namespaces, " .. docs
        .. (#result.errors > 0 and (", " .. Addon.formatInt(#result.errors) .. " errors") or "")
        .. ". Type /reload to write it to disk."
    return result, summary
end
