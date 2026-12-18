-- Canonical fixture form (fixtures/1.0/README.md), serialization back to source text
-- (language.md section 9.2) and the edit merge (language.md section 7).
local _, ns = ...
local OpenUI = ns.OpenUI
local Values, Source, Lexer, Parser, Eval = OpenUI.Values, OpenUI.Source, OpenUI.Lexer, OpenUI.Parser, OpenUI.Eval

local NULL = OpenUI.null
local array, isArray = OpenUI.array, OpenUI.isArray
local isNode, isAction, isBinding = Values.isNode, Values.isAction, Values.isBinding
local formatNumber = OpenUI.util.formatNumber
local concat, sort = table.concat, table.sort
local find, gsub, byte, sub, format = string.find, string.gsub, string.byte, string.sub, string.format

-- ---------------------------------------------------------------------------------------------
-- summarize

local summarizeValue
summarizeValue = function(v, depth)
    if type(v) ~= "table" then return v end
    if v == NULL then return NULL end
    if depth > 200 then return NULL end
    if isNode(v) then
        local props = {}
        for key, value in pairs(v.props) do
            if value ~= nil and value ~= NULL then props[key] = summarizeValue(value, depth + 1) end
        end
        return { type = v.type, props = props }
    end
    if isAction(v) then
        local steps = {}
        for i = 1, #v.actions do
            local step = v.actions[i]
            local args = {}
            for j = 1, #step.args do args[j] = summarizeValue(step.args[j], depth + 1) end
            steps[i] = { action = step.action, args = array(args) }
        end
        return { actions = array(steps) }
    end
    if isBinding(v) then return { ["$binding"] = v["$binding"] } end
    if isArray(v) then
        local out = {}
        for i = 1, #v do out[i] = summarizeValue(v[i], depth + 1) end
        return array(out)
    end
    local out = {}
    for key, value in pairs(v) do out[key] = summarizeValue(value, depth + 1) end
    return out
end

local function copyList(list)
    local out = {}
    for i = 1, #(list or {}) do out[i] = list[i] end
    return array(out)
end

-- The canonical form of a result as plain Lua data: root, errors as { code, statementId },
-- unresolved, orphans, incomplete, state and statements.
function OpenUI.summarize(result)
    if type(result) ~= "table" then result = {} end
    local errors = {}
    local list = type(result.errors) == "table" and result.errors or {}
    for i = 1, #list do
        local err = list[i]
        errors[i] = { code = err.code, statementId = err.statementId }
    end
    local state = {}
    for name, value in pairs(result.state or {}) do state[name] = summarizeValue(value, 0) end
    return {
        root = result.root and summarizeValue(result.root, 0) or NULL,
        errors = array(errors),
        unresolved = copyList(result.unresolved),
        orphans = copyList(result.orphans),
        incomplete = result.incomplete and true or false,
        state = state,
        statements = copyList(result.statements),
    }
end

-- ---------------------------------------------------------------------------------------------
-- serialize

local ESCAPES = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\t"] = "\\t", ["\r"] = "\\r" }

local function quote(s)
    s = gsub(s, '[%c"\\]', function(c)
        return ESCAPES[c] or format("\\u%04x", byte(c))
    end)
    return '"' .. s .. '"'
end

local function keyText(key)
    if find(key, "^[A-Za-z_][A-Za-z0-9_]*$") and key ~= "true" and key ~= "false" and key ~= "null" then
        return key
    end
    if find(key, "^[0-9]+$") then return key end
    return quote(key)
end

local function sortedKeys(map)
    local keys, n = {}, 0
    for key in pairs(map) do
        n = n + 1
        keys[n] = key
    end
    sort(keys)
    return keys
end

local function isName(s)
    return type(s) == "string" and find(s, "^[A-Za-z_][A-Za-z0-9_]*$") ~= nil
end

local function isStateName(s)
    return type(s) == "string" and find(s, "^%$[A-Za-z_][A-Za-z0-9_]*$") ~= nil
end

-- Serializes the rendered tree of `result` back to OpenUI Lang. The entry is written first as
-- `root`, every other named component becomes its own statement (children before parents), and
-- the state defaults follow.
function OpenUI.serialize(result, library)
    if type(result) ~= "table" then return "" end
    if type(library) ~= "table" then library = {} end
    local components = library.components or {}
    local root = result.root
    local lines = {}
    local emitted = {}
    local valueText

    local function nodeCall(node, depth)
        local def = components[node.type]
        local args, last = {}, 0
        if def and def.props then
            for i = 1, #def.props do
                local value = node.props[def.props[i].name]
                if value == nil or value == NULL then
                    args[i] = "null"
                else
                    args[i] = valueText(value, depth + 1)
                    last = i
                end
            end
        else
            local keys = sortedKeys(node.props)
            for i = 1, #keys do
                args[i] = valueText(node.props[keys[i]], depth + 1)
                last = i
            end
        end
        for i = #args, last + 1, -1 do args[i] = nil end
        return node.type .. "(" .. concat(args, ", ") .. ")"
    end

    local function stepText(step, depth)
        local name, args = step.action, step.args
        local parts = {}
        if name == "Set" then
            parts[1] = isStateName(args[1]) and args[1] or "$_"
            parts[2] = valueText(args[2] == nil and NULL or args[2], depth + 1)
        elseif name == "Reset" or name == "Run" then
            for i = 1, #args do parts[i] = tostring(args[i]) end
        else
            for i = 1, #args do parts[i] = valueText(args[i], depth + 1) end
        end
        return "@" .. name .. "(" .. concat(parts, ", ") .. ")"
    end

    valueText = function(v, depth)
        local t = type(v)
        if t == "string" then return quote(v) end
        if t == "number" then
            if v ~= v or v == math.huge or v == -math.huge then return "0" end
            return formatNumber(v)
        end
        if t == "boolean" then return v and "true" or "false" end
        if v == nil or v == NULL or depth > 200 then return "null" end
        if isNode(v) then
            local id = v.statementId
            if isName(id) and id ~= "root" and v ~= root then
                if not emitted[id] then
                    emitted[id] = true
                    local text = nodeCall(v, depth)
                    lines[#lines + 1] = id .. " = " .. text
                end
                return id
            end
            return nodeCall(v, depth)
        end
        if isAction(v) then
            local parts = {}
            for i = 1, #v.actions do parts[i] = stepText(v.actions[i], depth) end
            return "Action([" .. concat(parts, ", ") .. "])"
        end
        if isBinding(v) then return v["$binding"] end
        if isArray(v) then
            local parts = {}
            for i = 1, #v do parts[i] = valueText(v[i], depth + 1) end
            return "[" .. concat(parts, ", ") .. "]"
        end
        local keys = sortedKeys(v)
        local parts = {}
        for i = 1, #keys do
            parts[i] = keyText(keys[i]) .. ": " .. valueText(v[keys[i]], depth + 1)
        end
        return "{" .. concat(parts, ", ") .. "}"
    end

    local out = {}
    if root then
        out[1] = "root = " .. nodeCall(root, 0)
        for i = 1, #lines do out[#out + 1] = lines[i] end
    end
    local state = result.state or {}
    local names = sortedKeys(state)
    for i = 1, #names do
        if isStateName(names[i]) then
            out[#out + 1] = names[i] .. " = " .. valueText(state[names[i]], 0)
        end
    end
    return concat(out, "\n")
end

-- ---------------------------------------------------------------------------------------------
-- merge

local function readStatements(text)
    local prepared = Source.prepare(text, true)
    local scanned = Lexer.scanAll(prepared)
    local out = {}
    for i = 1, #scanned do
        local s = scanned[i]
        local ast = Parser.parseExpression(s.tokens, s.count)
        if ast then
            out[#out + 1] = {
                name = s.name,
                ast = ast,
                kind = Parser.statementKind(s.name, ast),
                text = sub(prepared, s.start, s.stop),
                deletes = ast.k == "null" and s.count == 1,
            }
        end
    end
    return out
end

-- Merges an edit-mode patch into the current program and returns the merged source text:
-- replace by name, append new names, `name = null` deletes, then statements `root` cannot reach
-- are removed (only when there is a `root` statement; state declarations are always kept).
local function merge(current, patch)
    local byName, order = {}, {}
    local base = readStatements(current)
    for i = 1, #base do
        local stmt = base[i]
        if not byName[stmt.name] then order[#order + 1] = stmt.name end
        byName[stmt.name] = stmt
    end
    local edits = readStatements(patch)
    for i = 1, #edits do
        local stmt = edits[i]
        if stmt.deletes then
            byName[stmt.name] = nil
        else
            if not byName[stmt.name] then
                local known = false
                for j = 1, #order do
                    if order[j] == stmt.name then
                        known = true
                        break
                    end
                end
                if not known then order[#order + 1] = stmt.name end
            end
            byName[stmt.name] = stmt
        end
    end
    local kept = {}
    for i = 1, #order do
        if byName[order[i]] then kept[#kept + 1] = order[i] end
    end
    local reach = nil
    if byName.root then reach = Eval.reachable(byName, kept, "root") end
    local lines = {}
    for i = 1, #kept do
        local stmt = byName[kept[i]]
        if not reach or stmt.kind ~= "value" or reach[stmt.name] then
            lines[#lines + 1] = stmt.text
        end
    end
    return concat(lines, "\n")
end

-- Never raises. When either text cannot be read (for example nesting beyond the parser limit),
-- the current program is returned unchanged with the reason as a second value.
function OpenUI.merge(current, patch)
    if type(current) ~= "string" then current = "" end
    if type(patch) ~= "string" then patch = "" end
    local ok, merged = pcall(merge, current, patch)
    if ok then return merged end
    local reason = type(merged) == "table" and merged.message or tostring(merged)
    return current, reason
end
