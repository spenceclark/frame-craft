-- Renderer: an OpenUI session wired to a View (docs/contracts.md section 5).
--
--   local panel = FC.Renderer.new({ panelId = id, title = title, toolkit = tk, data = ds,
--                                   store = savedTable, onDiagnostics = function(result) end })
--   panel:append(chunk) ... panel:finish()      -- streaming
--   panel:setSource(source)                      -- deployed: one chunk plus finish
--   panel:destroy()
local _, ns = ...
local FC = ns.FrameCraft
local Util = FC.Util

local Renderer = {}
Renderer.__index = Renderer
FC.Renderer = Renderer

local DEFAULT_LIMITS = { maxSourceBytes = 65536, maxStatements = 256, maxNodes = 256, maxDepth = 24 }

-- Does this data source run queries (docs/contracts.md section 5.2)?
local function runsQueries(data)
    return type(data) == "table" and type(data.query) == "function" and type(data.watch) == "function"
end

function Renderer.new(opts)
    local OpenUI = ns.OpenUI
    if not OpenUI or type(OpenUI.new) ~= "function" then
        error("FrameCraft.Renderer needs the OpenUI runtime (lua/openui) to be loaded first")
    end
    local self = setmetatable({}, Renderer)
    self.onDiagnostics = opts.onDiagnostics
    self.onError = opts.onError
    self.view = FC.View.new({
        toolkit = opts.toolkit,
        data = opts.data,
        store = opts.store,
        panelId = opts.panelId,
        title = opts.title,
        onError = opts.onError,
        onState = function(name, value) self:setState(name, value) end,
    })
    -- State variables ($goal) the player set with a Slider, saved with the panel's preferences.
    local store = opts.store
    if type(store) == "table" and type(store.state) ~= "table" then store.state = {} end
    self.store = store
    self.data = opts.data
    self.toolkit = opts.toolkit
    self.runsQueries = runsQueries(opts.data)
    self.queries = {}               -- statementId -> running query
    self.queryScheduled = false
    self.session = OpenUI.new({
        library = opts.library or ns.FrameCraftLibrary,
        limits = opts.limits or DEFAULT_LIMITS,
        functions = opts.functions or FC.Functions,
        queries = self.runsQueries,
        state = type(store) == "table" and store.state or nil,
    })
    return self
end

-- queries ---------------------------------------------------------------------------------
-- The session lists the program's queries once the stream has ended; the renderer runs each one
-- through the data source, hands the result back to the session and runs it again whenever the
-- data source says its data may have changed (coalesced to one run per frame).

local NULL_KEY = "\1null"

-- Stable text for query arguments (OpenUI values: objects in key order).
local function argsKey(v, depth)
    local kind = type(v)
    if kind ~= "table" then return Util.key(v) .. ":" .. kind end
    if v == ns.OpenUI.null then return NULL_KEY end
    if depth > 8 then return "?" end
    local parts = {}
    if ns.OpenUI.isArray(v) then
        for i = 1, #v do parts[i] = argsKey(v[i], depth + 1) end
        return "[" .. table.concat(parts, ",") .. "]"
    end
    local keys = {}
    for key in pairs(v) do keys[#keys + 1] = key end
    table.sort(keys)
    for i = 1, #keys do parts[i] = keys[i] .. "=" .. argsKey(v[keys[i]], depth + 1) end
    return "{" .. table.concat(parts, ",") .. "}"
end

-- OpenUI values to plain Lua for the data source: null is nil, lists are plain lists.
local function plain(v, depth)
    if type(v) ~= "table" then return v end
    if v == ns.OpenUI.null or depth > 8 then return nil end
    local out = {}
    for key, value in pairs(v) do out[key] = plain(value, depth + 1) end
    return out
end

local function same(a, b, depth)
    if a == b then return true end
    if type(a) ~= "table" or type(b) ~= "table" or depth > 12 then return false end
    for key, value in pairs(a) do
        if not same(value, b[key], depth + 1) then return false end
    end
    for key in pairs(b) do
        if a[key] == nil then return false end
    end
    return true
end

-- Run one query. Returns true when its result changed.
local function runQuery(self, entry)
    local ok, value = pcall(self.data.query, self.data, entry.tool, entry.args)
    if not ok then
        if not entry.failed and self.onError then
            pcall(self.onError, "query " .. tostring(entry.tool) .. " failed: " .. tostring(value))
        end
        entry.failed = true
        value = nil
    end
    -- nil means unknown: the last known result stays (the defaults until there is one).
    if value == nil and entry.last ~= nil then return false end
    if entry.ran and same(value, entry.last, 0) then return false end
    entry.ran = true
    entry.last = value
    self.session:setQueryResult(entry.statementId, value ~= nil and ns.OpenUI.fromLua(value) or nil)
    return true
end

local function stopQuery(self, entry)
    if entry.token ~= nil then
        pcall(self.data.unsubscribe, self.data, entry.token)
        entry.token = nil
    end
end

local sync

local function scheduleRuns(self)
    if self.queryScheduled or self.destroyed then return end
    self.queryScheduled = true
    self.toolkit:schedule(function()
        self.queryScheduled = false
        if self.destroyed then return end
        local changed = false
        for _, entry in pairs(self.queries) do
            if entry.dirty then
                entry.dirty = false
                if runQuery(self, entry) then changed = true end
            end
        end
        if changed then sync(self, true) end
    end)
end

-- Start, restart or stop queries so they match the finished result. Returns true when a query
-- result changed (the caller reads the result again).
local function reconcileQueries(self, result)
    if not self.runsQueries or type(result) ~= "table" or not result.finished then return false end
    local list = result.queries
    if type(list) ~= "table" then return false end
    local changed, wanted = false, {}
    for i = 1, #list do
        local q = list[i]
        local id = q.statementId
        local key = q.tool .. "\0" .. argsKey(q.args, 0) .. "\0" .. Util.key(q.refreshSeconds)
        wanted[id] = true
        local entry = self.queries[id]
        if entry and entry.key ~= key then
            stopQuery(self, entry)
            entry = nil
        end
        if not entry then
            entry = { statementId = id, key = key, tool = q.tool, args = plain(q.args, 0) or {} }
            self.queries[id] = entry
            local renderer = self
            local ok, token = pcall(self.data.watch, self.data, q.tool, entry.args, function()
                entry.dirty = true
                scheduleRuns(renderer)
            end, q.refreshSeconds)
            entry.token = ok and token or nil
            if runQuery(self, entry) then changed = true end
        end
    end
    for id, entry in pairs(self.queries) do
        if not wanted[id] then
            stopQuery(self, entry)
            self.queries[id] = nil
            self.session:setQueryResult(id, nil)
            changed = true
        end
    end
    return changed
end

sync = function(self, finished)
    local result = self.session:getResult()
    -- A query's arguments can read another query's result: settle in a few rounds at most.
    for _ = 1, 4 do
        if not (finished and reconcileQueries(self, result)) then break end
        result = self.session:getResult()
    end
    -- Forget saved state variables the complete program no longer declares.
    local saved = self.store and self.store.state
    if finished and type(saved) == "table" and result and type(result.statements) == "table" then
        local declared = {}
        for i = 1, #result.statements do declared[result.statements[i]] = true end
        for name in pairs(saved) do
            if not declared[name] then saved[name] = nil end
        end
    end
    self.view:setTree(result and result.root or nil, finished)
    if self.onDiagnostics then self.onDiagnostics(result) end
    return result
end

function Renderer:append(chunk)
    self.session:append(chunk)
    return sync(self, false)
end

function Renderer:finish()
    self.session:finish()
    return sync(self, true)
end

function Renderer:setSource(source)
    self.session:append(source)
    self.session:finish()
    return sync(self, true)
end

-- A state variable changed in game: remember it and re-evaluate. Only numbers, strings and
-- booleans are kept.
function Renderer:setState(name, value)
    if self.destroyed or type(name) ~= "string" then return end
    local kind = type(value)
    if kind ~= "number" and kind ~= "string" and kind ~= "boolean" then return end
    if type(self.store) == "table" and type(self.store.state) == "table" then
        self.store.state[name] = value
    end
    self.session:setState(name, value)
    return sync(self, self.view.finished)
end

function Renderer:getResult()
    return self.session:getResult()
end

-- Paint immediately instead of waiting for the toolkit's next frame.
function Renderer:flush()
    return self.view:flush()
end

function Renderer:destroy()
    self.destroyed = true
    for id, entry in pairs(self.queries) do
        stopQuery(self, entry)
        self.queries[id] = nil
    end
    self.view:destroy()
    if self.session.dispose then self.session:dispose() end
end
