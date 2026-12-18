-- Preview data source: docs/contracts.md section 5.2 backed by a MOCK character.
--
-- Nothing here comes from a game client. The numbers are a fixture so that game-backed
-- components (GoldBalance, BagCapacity, ItemTracker) have something to show in Studio, and
-- they can be poked from the page's "mock data" strip to show that panels react to changes.
local _, ns = ...
local Studio = ns.Studio

-- The mock character. Item names are placeholders for the preview, not verified game data.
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
    self.subs = {}      -- token -> { topic, arg, fn }
    self.nextToken = 0
    return self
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
        if sub.topic == topic and (sub.arg == nil or arg == nil or sub.arg == arg) then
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
