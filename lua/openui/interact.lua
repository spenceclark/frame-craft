-- Level 2 of OpenUI Lang: what a click or typing does (language.md sections 5.2, 5.3 and 6).
-- OpenUI.mount(session, host) wraps a live session and runs action plans, the host's tools for
-- Query and Mutation statements, and form state. No UI here: a host's components report clicks and
-- typing, and receive events through host.onEvent. Pure Lua, no game globals (docs/contracts.md
-- section 4).
local _, ns = ...
local OpenUI = ns.OpenUI
local Values = OpenUI.Values

local NULL = OpenUI.null
local array, isArray = OpenUI.array, OpenUI.isArray
local isNode, isAction, isBinding, isObject = Values.isNode, Values.isAction, Values.isBinding, Values.isObject
local joinText = Values.joinText
local formatNumber = OpenUI.util.formatNumber
local sort, concat = table.sort, table.concat

-- Bounds that keep a bad program or a bad tool from looping: queries that feed each other settle
-- in at most MAX_SYNC passes, and one plan runs at most MAX_STEPS actions.
local MAX_SYNC = 16
local MAX_STEPS = 256
local MAX_DEPTH = 32

local Mount = {}
Mount.__index = Mount
OpenUI.Mount = Mount

-- Deterministic text for a value, to tell whether a query's arguments changed.
local function encode(v, depth)
    local t = type(v)
    if t == "string" then return string.format("%q", v) end
    if t == "number" then return formatNumber(v) end
    if t == "boolean" then return v and "true" or "false" end
    if v == nil or v == NULL then return "null" end
    if t ~= "table" or depth > MAX_DEPTH then return "?" end
    local parts = {}
    if isArray(v) then
        for i = 1, #v do parts[i] = encode(v[i], depth + 1) end
        return "[" .. concat(parts, ",") .. "]"
    end
    local keys = {}
    for key in pairs(v) do
        if type(key) == "string" then keys[#keys + 1] = key end
    end
    sort(keys)
    for i = 1, #keys do parts[i] = string.format("%q", keys[i]) .. ":" .. encode(v[keys[i]], depth + 1) end
    return "{" .. concat(parts, ",") .. "}"
end

-- A copy for an event, so a later write never changes what the host already received.
local function copy(v, depth)
    if type(v) ~= "table" or v == NULL or depth > MAX_DEPTH then return v end
    if isNode(v) or isAction(v) then return v end
    if isBinding(v) then return copy(v.value, depth + 1) end
    local out = {}
    if isArray(v) then
        for i = 1, #v do out[i] = copy(v[i], depth + 1) end
        return array(out)
    end
    for key, value in pairs(v) do out[key] = copy(value, depth + 1) end
    return out
end

local function sortedKeys(map)
    local keys = {}
    for key in pairs(map) do keys[#keys + 1] = key end
    sort(keys)
    return keys
end

-- session: an OpenUI session (OpenUI.new). host (all optional):
--   tools   = { [name] = function(args) return result end }  -- read at call time; raise to fail
--   onEvent = function(event) end      -- continue_conversation, open_url and custom action events
--   onError = function(err) end        -- tool-not-found and tool-error, also kept in :getErrors()
--   forms   = { Form = "name" }        -- component type -> the prop that names its form
function OpenUI.mount(session, host)
    host = host or {}
    session:setInteractive()
    return setmetatable({
        session = session,
        tools = host.tools or {},
        onEvent = host.onEvent,
        onError = host.onError,
        forms = host.forms or { Form = "name" },
        pageFields = {},        -- page-level fields: name -> { value, componentType }
        formFields = {},        -- form name -> fields
        queryKeys = {},         -- query statementId -> the tool and arguments of its last run
        errors = {},
        started = false,
    }, Mount)
end

function Mount:getResult()
    return self.session:getResult()
end

function Mount:getErrors()
    return self.errors
end

local function fail(self, code, statementId, message, hint)
    local err = {
        source = "runtime",
        code = code,
        statementId = statementId,
        message = message,
        hint = hint,
    }
    local errors = self.errors
    errors[#errors + 1] = err
    if self.onError then pcall(self.onError, err) end
    return err
end

local function toolNames(self)
    local names = {}
    for name, fn in pairs(self.tools) do
        if type(fn) == "function" then names[#names + 1] = name end
    end
    sort(names)
    if #names == 0 then return "Available tools: none" end
    return "Available tools: " .. concat(names, ", ")
end

-- One tool call. Returns ok, value (the result as OpenUI values) or ok=false, err.
local function callTool(self, tool, args, statementId)
    local fn = self.tools[tool]
    if type(fn) ~= "function" then
        return false, fail(self, "tool-not-found", statementId, 'no tool named "' .. tool .. '"', toolNames(self))
    end
    local ok, value = pcall(fn, args)
    if not ok then
        return false, fail(self, "tool-error", statementId, 'tool "' .. tool .. '" failed: ' .. tostring(value))
    end
    return true, OpenUI.fromLua(value)
end

-- ---------------------------------------------------------------------------------------------
-- Queries (language.md section 6.1)

local function findEntry(list, statementId)
    if not list then return nil end
    for i = 1, #list do
        if list[i].statementId == statementId then return list[i] end
    end
    return nil
end

local function runQuery(self, entry)
    local id = entry.statementId
    self.queryKeys[id] = encode(entry.tool, 0) .. encode(entry.args, 0)
    local ok, value = callTool(self, entry.tool, entry.args, id)
    -- A failed fetch keeps the last result (or the defaults); it runs again when retried.
    if ok then self.session:setQueryResult(id, value) end
    return ok
end

-- Runs every query that has not run with its current arguments yet. Called after the stream has
-- ended and after every state write; a host that writes state itself calls it too.
function Mount:sync()
    local session = self.session
    if not self.started then return self end
    for _ = 1, MAX_SYNC do
        local result = session:getResult()
        if not result.finished then return self end
        local list = result.queries or {}
        local listed, ran = {}, false
        for i = 1, #list do
            local entry = list[i]
            local id = entry.statementId
            listed[id] = true
            if self.queryKeys[id] ~= encode(entry.tool, 0) .. encode(entry.args, 0) then
                runQuery(self, entry)
                ran = true
                -- Its result can change the arguments of the queries after it: read again.
                break
            end
        end
        -- A query that left the program forgets its result.
        for id in pairs(self.queryKeys) do
            if not listed[id] then
                self.queryKeys[id] = nil
                session:setQueryResult(id, nil)
            end
        end
        if not ran then return self end
    end
    return self
end

-- The host calls this once the stream has finished: queries run when streaming ends.
function Mount:start()
    self.started = true
    return self:sync()
end

-- ---------------------------------------------------------------------------------------------
-- State and form fields (language.md sections 5.2 and 5.3)

-- Writes a state variable, as a two-way binding or @Set does, and re-runs the queries it feeds.
function Mount:setState(name, value)
    self.session:setState(name, value)
    return self:sync()
end

-- Writes a form field: under `formName`, or page-level when it is nil. Fields persist across
-- parses. componentType is up to the host's components (the fixtures use "input").
function Mount:setField(formName, componentType, name, value)
    if type(name) ~= "string" then return self end
    local fields
    if type(formName) == "string" then
        fields = self.formFields[formName]
        if not fields then
            fields = {}
            self.formFields[formName] = fields
        end
    else
        fields = self.pageFields
    end
    fields[name] = { value = value, componentType = componentType }
    return self
end

-- The form state an event carries (language.md section 6.3): inside a form, that form's fields
-- under its name; outside, the page's $variables with their plain values plus the page fields.
function Mount:formState(formName)
    if type(formName) == "string" then
        return { [formName] = copy(self.formFields[formName] or {}, 0) }
    end
    local out = {}
    local state = self.session:getResult().state or {}
    for name, value in pairs(state) do
        if type(name) == "string" and name:sub(1, 1) == "$" then out[name] = copy(value, 0) end
    end
    for name, field in pairs(self.pageFields) do out[name] = copy(field, 0) end
    return out
end

-- ---------------------------------------------------------------------------------------------
-- Finding a node in the current tree

-- Depth first through the tree. visit(node, formName) returns true to stop.
local function walk(self, v, formName, visit, depth)
    if type(v) ~= "table" or v == NULL or depth > 200 then return false end
    if isAction(v) or isBinding(v) then return false end
    if isNode(v) then
        if visit(v, formName) then return true end
        local formProp = self.forms[v.type]
        if formProp then
            local name = v.props[formProp]
            if type(name) == "string" then formName = name end
        end
        local props = v.props
        local keys = sortedKeys(props)
        for i = 1, #keys do
            if walk(self, props[keys[i]], formName, visit, depth + 1) then return true end
        end
        return false
    end
    if isArray(v) then
        for i = 1, #v do
            if walk(self, v[i], formName, visit, depth + 1) then return true end
        end
        return false
    end
    local keys = sortedKeys(v)
    for i = 1, #keys do
        if walk(self, v[keys[i]], formName, visit, depth + 1) then return true end
    end
    return false
end

local function findBy(self, field, wanted)
    local found, foundForm = nil, nil
    walk(self, self.session:getResult().root, nil, function(node, formName)
        if node[field] == wanted then
            found, foundForm = node, formName
            return true
        end
        return false
    end, 0)
    return found, foundForm
end

-- The first node whose statement is `statementId`, and the name of its nearest enclosing form.
function Mount:find(statementId)
    return findBy(self, "statementId", statementId)
end

-- The node at instance path `path` (node.path) and its form.
function Mount:findPath(path)
    return findBy(self, "path", path)
end

-- ---------------------------------------------------------------------------------------------
-- Actions (language.md section 6.3)

local function emit(self, event)
    if self.onEvent then
        local ok, err = pcall(self.onEvent, event)
        if not ok then fail(self, "runtime-error", nil, "the host's event handler failed: " .. tostring(err)) end
    end
end

local function event(self, kind, message, params, formName)
    local e = {
        type = kind,
        humanFriendlyMessage = message,
        params = params,
        formName = formName,
        formState = self:formState(formName),
    }
    emit(self, e)
end

-- Runs @Run on a mutation. Returns false when it failed, which stops the plan.
local function runMutation(self, entry)
    local session, id = self.session, entry.statementId
    local current = session.mutationStates and session.mutationStates[id]
    -- While loading, a second run is rejected (language.md section 6.2).
    if type(current) == "table" and current.status == "loading" then return false end
    session:setMutationState(id, { status = "loading", data = NULL, error = NULL })
    local ok, value = callTool(self, entry.tool, entry.args, id)
    if ok then
        session:setMutationState(id, { status = "success", data = value, error = NULL })
    else
        session:setMutationState(id, { status = "error", data = NULL, error = value.code .. ": " .. value.message })
    end
    self:sync()
    return ok
end

local STEPS = {}

STEPS.Set = function(self, args)
    local name = args[1]
    if type(name) ~= "string" then return true end
    local value = args[2]
    if value == nil then value = NULL end
    self:setState(name, copy(value, 0))
    return true
end

STEPS.Reset = function(self, args)
    for i = 1, #args do
        if type(args[i]) == "string" then self.session:setState(args[i], nil) end
    end
    self:sync()
    return true
end

STEPS.Run = function(self, args)
    local name = args[1]
    local result = self.session:getResult()
    local mutation = findEntry(result.mutations, name)
    if mutation then return runMutation(self, mutation) end
    local query = findEntry(result.queries, name)
    -- Fetching a query again never stops the plan, even when it fails.
    if query then runQuery(self, query) end
    return true
end

STEPS.ToAssistant = function(self, args, formName)
    local params = nil
    local context = args[2]
    if context ~= nil and context ~= NULL then params = { context = copy(context, 0) } end
    event(self, "continue_conversation", joinText(args[1]), params, formName)
    return true
end

STEPS.OpenUrl = function(self, args, formName)
    event(self, "open_url", "", { url = joinText(args[1]) }, formName)
    return true
end

-- One action of a plan. Returns false to stop the remaining actions.
function Mount:step(action, formName)
    local name, args = action.action, action.args or {}
    local run = STEPS[name]
    if run then return run(self, args, formName) end
    -- A custom action from the library: an event named after it, its arguments by param name.
    local lib = self.session.library or {}
    local def = lib.actions and lib.actions[name]
    if not def then return true end
    local params, defs = {}, def.params or {}
    for i = 1, #defs do
        local value = args[i]
        if value ~= nil and value ~= NULL then params[defs[i].name] = copy(value, 0) end
    end
    event(self, name, "", params, formName)
    return true
end

-- Runs the Action in prop `prop` (default "action") of `node`, a node of the current tree, in
-- order. formName defaults to the node's nearest enclosing form. Each action is
-- read again from the latest tree before it runs, so its values see what the actions before it
-- wrote (language.md section 6.3: @Set evaluates its value when it runs). A plain list of
-- actions is data, not an Action, and does nothing. Returns false when nothing ran or a mutation
-- failed.
function Mount:run(node, prop, formName)
    if not isNode(node) then return false end
    prop = prop or "action"
    local path = node.path
    if not isAction(node.props[prop]) then return false end
    for i = 1, MAX_STEPS do
        local current, form = self:findPath(path)
        local plan = current and current.props[prop]
        if not isAction(plan) then return i > 1 end
        local action = plan.actions[i]
        if not action then return true end
        if not self:step(action, formName or form) then return false end
    end
    return true
end
