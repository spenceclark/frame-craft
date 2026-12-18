-- A scriptable data source (docs/contracts.md section 5.2) for tests.
local _, ns = ...
ns.Testing = ns.Testing or {}

local MockData = {}
MockData.__index = MockData
ns.Testing.MockData = MockData

-- Never tostring() a number for a key: Lua 5.3+ prints 3858.0 for a float.
local function keyOf(topic, arg)
    if type(arg) == "number" then
        return topic .. "\0" .. string.format("%d", math.floor(arg))
    elseif arg == nil then
        return topic .. "\0"
    end
    return topic .. "\0" .. tostring(arg)
end

-- values: { money = 123456, bags = { used = 10, total = 16 }, items = { [3858] = { count = 4, name = "..." } } }
function MockData.new(values)
    local self = setmetatable({}, MockData)
    self.values = {}
    self.subs = {}
    self.nextToken = 0
    self.active = 0
    values = values or {}
    if values.money ~= nil then self.values[keyOf("money", nil)] = values.money end
    if values.bags ~= nil then self.values[keyOf("bags", nil)] = values.bags end
    if values.items then
        for id, item in pairs(values.items) do self.values[keyOf("item", id)] = item end
    end
    return self
end

function MockData:get(topic, arg)
    return self.values[keyOf(topic, arg)]
end

function MockData:subscribe(topic, arg, fn)
    self.nextToken = self.nextToken + 1
    self.subs[self.nextToken] = { key = keyOf(topic, arg), fn = fn }
    self.active = self.active + 1
    return self.nextToken
end

function MockData:unsubscribe(token)
    if self.subs[token] then
        self.subs[token] = nil
        self.active = self.active - 1
    end
end

-- Change a value and notify its subscribers.
function MockData:set(topic, arg, value)
    local key = keyOf(topic, arg)
    self.values[key] = value
    local pending = {}
    for _, sub in pairs(self.subs) do
        if sub.key == key then pending[#pending + 1] = sub.fn end
    end
    for i = 1, #pending do pending[i]() end
end

-- Queries (docs/contracts.md section 5.2). values.queries = { [tool] = value or function(args) }.
-- runs[tool] counts calls; watchers are tokens in the same table as subscriptions.
function MockData:query(tool, args)
    self.queries = self.queries or {}
    self.runs = self.runs or {}
    self.runs[tool] = (self.runs[tool] or 0) + 1
    self.lastArgs = self.lastArgs or {}
    self.lastArgs[tool] = args
    local source = self.queries[tool]
    if type(source) == "function" then return source(args) end
    return source
end

function MockData:watch(tool, args, fn, refreshSeconds)
    self.nextToken = self.nextToken + 1
    self.subs[self.nextToken] = { key = "query\0" .. tool, fn = fn, refreshSeconds = refreshSeconds }
    self.active = self.active + 1
    return self.nextToken
end

-- Change what a query returns and notify its watchers.
function MockData:setQuery(tool, value)
    self.queries = self.queries or {}
    self.queries[tool] = value
    local key = "query\0" .. tool
    local pending = {}
    for _, sub in pairs(self.subs) do
        if sub.key == key then pending[#pending + 1] = sub.fn end
    end
    for i = 1, #pending do pending[i]() end
end
