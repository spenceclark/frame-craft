-- Preview data source: docs/contracts.md section 5.2 backed by a MOCK character.
--
-- Nothing here comes from a game client. The numbers are a fixture so that queries
-- (library-spec.json "tools") have something to show in Studio, and money, bag space and item
-- counts can be poked from the page's "mock data" strip to show that panels react to changes.
local _, ns = ...
local Studio = ns.Studio

-- The mock character. Item names are placeholders for the preview, not verified game data.
-- Spells the mock character knows, with a cooldown frozen at the given seconds left.
local MOCK_SPELLS = {
    ["Hammer of Justice"] = { id = 853, icon = 135963, remaining = 22, total = 60 },
    ["Lay on Hands"] = { id = 633, icon = 135928, remaining = 2440, total = 3600 },
    ["Divine Protection"] = { id = 498, icon = 135954, remaining = 0, total = 0 },
}

Studio.MockCharacter = {
    label = "Mock character (Studio preview fixture, not game data)",
    money = 1234567,                       -- copper: 123g 45s 67c
    bags = { used = 37, total = 68 },
    items = {
        [3858] = { count = 23, name = "Mithril Ore" },
        [7912] = { count = 12, name = "Solid Stone" },
        [2589] = { count = 40, name = "Linen Cloth" },
        [6948] = { count = 1, name = "Hearthstone" },
    },
    itemOrder = { 3858, 7912, 2589, 6948 },
    professions = {
        Mining = { level = 187, max = 225 },
    },
    reputations = {
        [72] = { name = "Stormwind", value = 4200, max = 6000, standing = "Friendly" },
    },
    -- Query results that the strip cannot change. Shapes follow library-spec.json "tools";
    -- icons are game file ids, which the preview draws as placeholders.
    queries = {
        player = { name = "Mockadin", level = 45, class = "Paladin", race = "Dwarf", xp = 40886,
            xpMax = 117500, rested = 4890, guild = nil },
        professions = { rows = {
            { name = "Blacksmithing", icon = 136241, level = 198, bonus = 0, max = 225, kind = "primary" },
            { name = "Mining", icon = 136248, level = 227, bonus = 4, max = 300, kind = "primary" },
            { name = "First Aid", icon = 135966, level = 270, bonus = 0, max = 300, kind = "secondary" },
            { name = "Cooking", icon = 133971, level = 6, bonus = 0, max = 75, kind = "secondary" },
        } },
        skills = { defense = 229, rows = {
            { skillId = 160, name = "Maces", group = "Weapon Skills", rank = 212, bonus = 5, max = 225 },
            { skillId = 172, name = "Two-Handed Swords", group = "Weapon Skills", rank = 178, bonus = 0,
                max = 225 },
            { skillId = 55, name = "Two-Handed Maces", group = "Weapon Skills", rank = 1, bonus = 0, max = 225 },
            { skillId = 95, name = "Defense", group = "Weapon Skills", rank = 225, bonus = 4, max = 225 },
            { skillId = 293, name = "Plate Mail", group = "Armor Proficiencies", rank = 1, bonus = 0, max = 1 },
            { skillId = 98, name = "Language: Common", group = "Languages", rank = 300, bonus = 0, max = 300 },
            { skillId = 111, name = "Language: Dwarven", group = "Languages", rank = 300, bonus = 0, max = 300 },
        } },
        reputations = { watched = "Stormwind", rows = {
            { factionId = 69, name = "Darnassus", group = "Alliance", standing = "Honored",
                value = 3378, max = 12000, atWar = false },
            { factionId = 54, name = "Gnomeregan Exiles", group = "Alliance", standing = "Friendly",
                value = 4640, max = 6000, atWar = false },
            { factionId = 47, name = "Ironforge", group = "Alliance", standing = "Honored",
                value = 308, max = 12000, atWar = false },
            { factionId = 72, name = "Stormwind", group = "Alliance", standing = "Honored",
                value = 9827, max = 12000, atWar = false },
            { factionId = 21, name = "Booty Bay", group = "Steamwheedle Cartel", standing = "Friendly",
                value = 2895, max = 6000, atWar = false },
            { factionId = 369, name = "Gadgetzan", group = "Steamwheedle Cartel", standing = "Friendly",
                value = 2226, max = 6000, atWar = false },
        } },
        quests = { count = 3, rows = {
            { questId = 261, title = "Down the Scarlet Path", level = 39, zone = "Desolace",
                complete = false, objectives = {
                    { text = "Scarlet Crusaders slain: 4/10", have = 4, need = 10, done = false } } },
            { questId = 92858, title = "WANTED: Ohk'zi", level = 43, zone = "Feralas",
                complete = false, objectives = {
                    { text = "Ohk'zi slain: 0/1", have = 0, need = 1, done = false } } },
            { questId = 2982, title = "The High Wilderness", level = 44, zone = "Feralas",
                complete = true, objectives = {} },
        } },
        equipment = { averageItemLevel = 42, rows = {
            { slot = "Head", slotId = 1, itemId = 10423, name = "Silvered Bronze Helm", icon = 133071,
                quality = "Uncommon", color = "#1eff00", itemLevel = 40 },
            { slot = "Chest", slotId = 5, itemId = 7929, name = "Orcish War Chain", icon = 132624,
                quality = "Uncommon", color = "#1eff00", itemLevel = 38 },
            { slot = "Main hand", slotId = 16, itemId = 1990, name = "Ballast Maul", icon = 133476,
                quality = "Rare", color = "#0070dd", itemLevel = 45 },
            { slot = "Off hand", slotId = 17, itemId = 3989, name = "Blocking Targe", icon = 134955,
                quality = "Common", color = "#ffffff", itemLevel = 36 },
        } },
        currencies = { rows = {
            { currencyId = 1792, name = "Honor Points", group = "Player vs. Player", icon = 2173919,
                count = 1420, capped = true, max = 25000 },
            { currencyId = 3402, name = "Merchant's Favor", group = "Professions & Tradeskills",
                icon = 135725, count = 7, capped = false, max = 7 },
        } },
        auras = function(args)
            if args and args.kind == "harmful" then
                return { unit = "player", count = 1, rows = {
                    { name = "Weakened Soul", hidden = false, icon = 135871, spellId = 6788, stacks = 0,
                        timed = true, remainingSeconds = 9, durationSeconds = 15,
                        timer = "aura:player:6788" } } }
            end
            return { unit = args and args.unit or "player", count = 6, rows = {
                { name = "Blessing of Might", hidden = false, icon = 135906, spellId = 19838, stacks = 0,
                    timed = true, remainingSeconds = 125, durationSeconds = 300, timer = "aura:player:19838" },
                { name = "Devotion Aura", hidden = false, icon = 135893, spellId = 465, stacks = 0,
                    timed = false, remainingSeconds = 0, durationSeconds = 0, timer = "aura:player:465" },
                { name = "Well Fed", hidden = false, icon = 136000, spellId = 18192, stacks = 0,
                    timed = true, remainingSeconds = 840, durationSeconds = 900, timer = "aura:player:18192" },
                { name = "Blessing of Wisdom", hidden = false, icon = 135970, spellId = 19742, stacks = 0,
                    timed = true, remainingSeconds = 410, durationSeconds = 600, timer = "aura:player:19742" },
                { name = "Righteous Fury", hidden = false, icon = 135962, spellId = 25780, stacks = 0,
                    timed = true, remainingSeconds = 1520, durationSeconds = 1800, timer = "aura:player:25780" },
                { name = "Seal of Righteousness", hidden = false, icon = 132325, spellId = 21084, stacks = 0,
                    timed = true, remainingSeconds = 18, durationSeconds = 30, timer = "aura:player:21084" },
            } }
        end,
        cooldowns = function(args)
            local rows = {}
            local spells = args and args.spells or {}
            for i = 1, math.min(#spells, 12) do
                local k = MOCK_SPELLS[spells[i]]
                -- Any other name is a known spell that is ready in the preview.
                local id = k and k.id or 90000 + i
                local running = k and k.remaining > 0
                rows[#rows + 1] = { name = spells[i], known = true, hidden = false,
                    ready = not running, timer = "cooldown:" .. id, icon = k and k.icon or nil,
                    spellId = id }
            end
            return { rows = rows }
        end,
        group = { inGroup = true, inRaid = false, count = 3, rows = {
            { name = "Mockadin", unit = "player", class = "Paladin", level = 45, online = true,
                dead = false, role = "tank" },
            { name = "Ja-Ki", unit = "party1", class = "Rogue", level = 39, online = true,
                dead = false, role = "damage" },
            { name = "Bamse-Maxer", unit = "party2", class = "Warrior", level = 36, online = true,
                dead = true, role = "damage" },
        } },
        lockouts = { count = 1, rows = {
            { name = "Scarlet Monastery", difficulty = "Normal", raid = false, players = 5, locked = true,
                extended = false, resetSeconds = 50000, bossesKilled = 2, bossesTotal = 4 },
        } },
        location = { zone = "Stormwind City", subZone = "Trade District", x = 61.2, y = 74.6,
            hasPosition = true, resting = true },
        time = { serverTime = "21:07", localTime = "21:07", dailyResetSeconds = 34083,
            weeklyResetSeconds = 379683 },
        stats = { strength = 120, agility = 60, stamina = 140, intellect = 70, spirit = 80,
            armor = 1934, attackPower = 240, critChance = 5.12, spellCritChance = 3.5,
            dodgeChance = 4.25 },
        pvp = { honorableKills = 31, sessionKills = 2, honor = 1420, honorMax = 25000 },
        friends = function(args)
            if args and args.list == "guild" then
                return { list = "guild", online = 2, total = 3, rows = {
                    { name = "Amy", level = 45, class = "Priest", zone = "Ironforge", online = true,
                        rank = "Officer" },
                    { name = "Bo", level = 31, class = "Hunter", zone = "Wetlands", online = true,
                        rank = "Member" },
                    { name = "Zed", level = 40, class = "Mage", zone = "Tanaris", online = false,
                        rank = "Member" },
                } }
            end
            return { list = "friends", online = 1, total = 2, rows = {
                { name = "Ja-Ki", level = 39, class = "Rogue", zone = "Feralas", online = true, rank = "" },
                { name = "Ulla", level = 52, class = "Druid", zone = "", online = false, rank = "" },
            } }
        end,
        pet = { active = false, name = "", level = 0, xp = 0, xpMax = 1 },
        mail = { hasNew = true, senders = { "Ja-Ki", "Auction House" } },
        durability = { lowestPercent = 62, rows = {
            { slot = "Head", current = 70, max = 70, percent = 100 },
            { slot = "Chest", current = 90, max = 115, percent = 78 },
            { slot = "Hands", current = 28, max = 45, percent = 62 },
            { slot = "Main hand", current = 75, max = 75, percent = 100 },
        } },
    },
}

local MockData = {}
MockData.__index = MockData
Studio.MockData = MockData

local function copyItem(item)
    return { count = item.count, name = item.name, icon = item.icon }
end

-- fixture: a table shaped like Studio.MockCharacter (copied, never modified). Default: that one.
function MockData.new(fixture)
    fixture = fixture or Studio.MockCharacter
    local self = setmetatable({}, MockData)
    self.label = fixture.label or "Mock data"
    self.money = fixture.money
    self.bags = fixture.bags and { used = fixture.bags.used, total = fixture.bags.total } or nil
    self.items, self.itemOrder = {}, {}
    local order = fixture.itemOrder
    if order == nil then
        order = {}
        for id in pairs(fixture.items or {}) do order[#order + 1] = id end
        table.sort(order)
    end
    for i = 1, #order do
        local item = fixture.items and fixture.items[order[i]]
        if item then
            self.items[order[i]] = copyItem(item)
            self.itemOrder[#self.itemOrder + 1] = order[i]
        end
    end
    self.professions = {}
    for name, value in pairs(fixture.professions or {}) do
        self.professions[name] = { level = value.level, max = value.max }
    end
    self.reputations = {}
    for id, value in pairs(fixture.reputations or {}) do
        self.reputations[id] = {
            name = value.name, value = value.value, max = value.max, standing = value.standing,
        }
    end
    self.fixedQueries = fixture.queries or {}
    self.subs = {}      -- token -> { topic, arg, fn }; a query watcher has topic "query", tool
    self.nextToken = 0
    return self
end

-- A fresh deep copy: the renderer compares results, so it must never get a shared table.
local function copy(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = copy(v) end
    return out
end

-- queries (docs/contracts.md section 5.2) ------------------------------------------------------

local ITEM_ICON = 134400   -- the question-mark icon; the preview has no game art anyway

local queryReaders = {}

function queryReaders.money(self)
    if self.money == nil then return nil end
    return { copper = self.money }
end

function queryReaders.bags(self)
    local bags = self.bags
    if not bags then return nil end
    return { used = bags.used, free = bags.total - bags.used, total = bags.total,
        rows = { { bag = 0, name = "Backpack", used = bags.used, total = bags.total } } }
end

function queryReaders.items(self, args)
    local rows = {}
    local ids = type(args) == "table" and args.itemIds or nil
    if type(ids) == "table" then
        for i = 1, math.min(#ids, 40) do
            local id = ids[i]
            if type(id) == "number" then
                local item = self.items[id]
                rows[#rows + 1] = {
                    itemId = id,
                    name = item and item.name or ("Item " .. string.format("%d", math.floor(id))),
                    icon = ITEM_ICON,
                    count = item and item.count or 0,
                }
            end
        end
    end
    -- Items by name (the game finds them in the bags): the sample character's own items keep
    -- their counts; any other name gets a small made-up count so the preview shows a row.
    local names = type(args) == "table" and args.names or nil
    if type(names) == "table" then
        for i = 1, #names do
            if #rows >= 40 then break end
            local name = names[i]
            if type(name) == "string" and name ~= "" then
                local id, item = nil, nil
                for itemId, candidate in pairs(self.items) do
                    if string.lower(candidate.name or "") == string.lower(name) then
                        id, item = itemId, candidate
                    end
                end
                local sample = 0
                for b = 1, #name do sample = sample + string.byte(name, b) end
                rows[#rows + 1] = {
                    itemId = id or 0,
                    name = item and item.name or name,
                    icon = ITEM_ICON,
                    count = item and item.count or sample % 25,
                }
            end
        end
    end
    return { rows = rows }
end

-- Which poke topic changes which query.
local QUERY_OF_TOPIC = { money = "money", bags = "bags", item = "items" }

function MockData:query(tool, args)
    local reader = queryReaders[tool]
    if reader then return reader(self, args) end
    local fixed = self.fixedQueries[tool]
    if type(fixed) == "function" then return fixed(args) end
    return copy(fixed)
end

-- A timer key from a query row (docs/contracts.md section 5.2), with plain numbers: the
-- preview has no secrets. Unknown spells are ready; anything else is unknown.
-- Aura timers in the preview: remaining and total seconds by spell id; 0 means no duration.
local MOCK_AURAS = { [6788] = { 9, 15 }, [19838] = { 125, 300 }, [465] = { 0, 0 },
    [18192] = { 840, 900 }, [19742] = { 410, 600 }, [25780] = { 1520, 1800 }, [21084] = { 18, 30 } }

function MockData:timer(key)
    if type(key) ~= "string" then return { status = "unknown" } end
    local aura = tonumber(string.match(key, "^aura:%a+:(%d+)$") or "")
    if aura then
        local times = MOCK_AURAS[aura]
        if not times then return { status = "unknown" } end
        if times[2] == 0 then return { status = "steady" } end
        return { status = "running", remaining = times[1], total = times[2], fill = false }
    end
    local id = tonumber(string.match(key, "^cooldown:(%d+)$") or "")
    if not id then return { status = "unknown" } end
    for _, spell in pairs(MOCK_SPELLS) do
        if spell.id == id then
            if spell.remaining <= 0 then return { status = "ready" } end
            return { status = "running", remaining = spell.remaining, total = spell.total, fill = true }
        end
    end
    return { status = "ready" }
end

-- Health and power behind a unit bar key ("health:party1"), plain in the preview.
local MOCK_UNITS = {
    player = { health = { 3420, 4211 }, power = { 1742, 1742 } },
    party1 = { health = { 2610, 4078 }, power = { 60, 100 } },
    party2 = { health = { 0, 3900 }, power = { 0, 100 } },
}

function MockData:unit(key)
    if type(key) ~= "string" then return { status = "unknown" } end
    local kind, unit = string.match(key, "^(%a+):(%w+)$")
    local values = unit and MOCK_UNITS[unit] and MOCK_UNITS[unit][kind]
    if not values then return { status = "unknown" } end
    return { status = "known", value = values[1], max = values[2] }
end

function MockData:watch(tool, args, fn)
    if type(fn) ~= "function" then error("mock data: watch needs a function", 2) end
    self.nextToken = self.nextToken + 1
    self.subs[self.nextToken] = { topic = "query", tool = tool, fn = fn }
    return self.nextToken
end

-- Plain values only, fresh tables every call. nil means unknown or unavailable.
function MockData:get(topic, arg)
    if topic == "money" then
        return self.money
    elseif topic == "bags" then
        local bags = self.bags
        if not bags then return nil end
        return { used = bags.used, total = bags.total }
    elseif topic == "item" then
        if type(arg) ~= "number" then return nil end
        local item = self.items[arg]
        -- The bags know how many of any item they hold; only the name can be unknown.
        if not item then return { count = 0 } end
        return copyItem(item)
    elseif topic == "profession" then
        local value = self.professions[arg]
        if not value then return nil end
        return { level = value.level, max = value.max }
    elseif topic == "reputation" then
        local value = self.reputations[arg]
        if not value then return nil end
        return { name = value.name, value = value.value, max = value.max, standing = value.standing }
    end
    return nil
end

function MockData:subscribe(topic, arg, fn)
    if type(fn) ~= "function" then error("mock data: subscribe needs a function", 2) end
    self.nextToken = self.nextToken + 1
    local token = self.nextToken
    self.subs[token] = { topic = topic, arg = arg, fn = fn }
    return token
end

function MockData:unsubscribe(token)
    if token ~= nil then self.subs[token] = nil end
end

function MockData:subscriptionCount()
    local count = 0
    for _ in pairs(self.subs) do count = count + 1 end
    return count
end

-- Tell subscribers of (topic, arg) that the value may have changed. Subscribers removed by an
-- earlier callback in the same round are skipped.
function MockData:notify(topic, arg)
    local tokens, count = {}, 0
    for token, sub in pairs(self.subs) do
        if (sub.topic == topic and (sub.arg == nil or arg == nil or sub.arg == arg))
            or (sub.topic == "query" and sub.tool == QUERY_OF_TOPIC[topic]) then
            count = count + 1
            tokens[count] = token
        end
    end
    table.sort(tokens)
    for i = 1, count do
        local sub = self.subs[tokens[i]]
        if sub then sub.fn() end
    end
    return count
end

local function wholeNumber(value, low)
    if type(value) ~= "number" or value ~= value then return nil end
    value = math.floor(value + 0.5)
    if value < low then value = low end
    return value
end

-- Change a mock value from the page and notify subscribers. Returns true when it changed.
--   poke("money", nil, copper)   poke("bags", nil, used, total)   poke("item", itemId, count)
function MockData:poke(topic, arg, a, b)
    if topic == "money" then
        local copper = wholeNumber(a, 0)
        if copper == nil or copper == self.money then return false end
        self.money = copper
    elseif topic == "bags" then
        local bags = self.bags or { used = 0, total = 0 }
        local total = wholeNumber(b, 0) or bags.total
        local used = wholeNumber(a, 0) or bags.used
        if used > total then used = total end
        if used == bags.used and total == bags.total and self.bags then return false end
        self.bags = { used = used, total = total }
    elseif topic == "item" then
        local count = wholeNumber(a, 0)
        if type(arg) ~= "number" or count == nil then return false end
        local item = self.items[arg]
        if not item then
            item = { count = 0 }
            self.items[arg] = item
            self.itemOrder[#self.itemOrder + 1] = arg
        end
        if item.count == count then return false end
        item.count = count
    else
        return false
    end
    self:notify(topic, arg)
    return true
end
