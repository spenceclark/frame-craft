-- Materialization: turns the statement table into the rendered tree (language.md sections 2, 3,
-- 5.1, 6.3 and 8). One pass per update: static analysis from the entry (reachability, unresolved
-- names, unknown functions), state defaults, then evaluation of the entry with validation against
-- the normalized library (docs/contracts.md section 3).
local _, ns = ...
local OpenUI = ns.OpenUI
local Values = OpenUI.Values

local Eval = {}
OpenUI.Eval = Eval

local NULL = OpenUI.null
local array, isArray = OpenUI.array, OpenUI.isArray
local isNode, isAction, isObject = Values.isNode, Values.isAction, Values.isObject
local toNumber, truthy, joinText, toText = Values.toNumber, Values.truthy, Values.joinText, Values.toText
local looseEquals, stringToNumber = Values.looseEquals, Values.stringToNumber
local formatNumber = OpenUI.util.formatNumber
local NODE_MT, ACTION_MT, BINDING_MT = Values.NODE_MT, Values.ACTION_MT, Values.BINDING_MT
local floor, ceil, fmod, abs, HUGE = math.floor, math.ceil, math.fmod, math.abs, math.huge
local sub, find, byte, gsub = string.sub, string.find, string.byte, string.gsub
local concat, sort = table.concat, table.sort

-- Internal marker for "nothing": an invalid component, an unresolved reference, an inline
-- Query/Mutation. Left out of arrays, null everywhere else. Never leaves this file.
local DROPPED = {}

local DEFAULT_LIMITS = {
    maxSourceBytes = 65536,
    maxStatements = 256,
    maxNodes = 256,
    maxDepth = 24,
    maxEvalSteps = 50000,
}
Eval.DEFAULT_LIMITS = DEFAULT_LIMITS
local MAX_EVAL_DEPTH = 1000

local RESERVED_FUNCTIONS = {
    Count = true, First = true, Last = true, Sum = true, Avg = true, Min = true, Max = true,
    Filter = true, Sort = true, Round = true, Abs = true, Floor = true, Ceil = true, Each = true,
    Set = true, Reset = true, Run = true, ToAssistant = true, OpenUrl = true, Action = true,
}

local function limitError(kind, message)
    error({ openuiLimit = kind, message = message }, 0)
end
Eval.limitError = limitError

-- ---------------------------------------------------------------------------------------------
-- Diagnostics

local hintCache = setmetatable({}, { __mode = "k" })

local function signatureHint(name, props)
    local cached = hintCache[props]
    if cached then return cached end
    local parts = {}
    for i = 1, #props do
        local prop = props[i]
        parts[i] = prop.name .. (prop.required and "*" or "")
    end
    local hint = "Signature: " .. name .. "(" .. concat(parts, ", ") .. "). * marks required"
    hintCache[props] = hint
    return hint
end

local function sortedKeys(map)
    local keys, n = {}, 0
    if map then
        for key in pairs(map) do
            n = n + 1
            keys[n] = key
        end
    end
    sort(keys)
    return keys
end

local function componentNames(lib)
    local order = lib.componentOrder
    if order and #order > 0 then return concat(order, ", ") end
    return concat(sortedKeys(lib.components), ", ")
end

local function functionNames(lib)
    local names = {
        "Count", "First", "Last", "Sum", "Avg", "Min", "Max", "Filter", "Sort", "Round", "Abs",
        "Floor", "Ceil", "Each", "Set", "Reset", "Run", "ToAssistant", "OpenUrl",
    }
    local custom = sortedKeys(lib.functions)
    for i = 1, #custom do names[#names + 1] = custom[i] end
    custom = sortedKeys(lib.actions)
    for i = 1, #custom do names[#names + 1] = custom[i] end
    for i = 1, #names do names[i] = "@" .. names[i] end
    return concat(names, ", ")
end

local function lineCol(ctx, stmt, pos)
    local text = ctx.text
    if not (text and stmt and stmt.line and pos) or pos < stmt.start then return nil, nil end
    if pos > #text + 1 then pos = #text + 1 end
    local line = stmt.line
    local lineStart = stmt.lineStart or stmt.start
    local p = stmt.start
    while true do
        local nl = find(text, "\n", p, true)
        if not nl or nl >= pos then break end
        line = line + 1
        lineStart = nl + 1
        p = nl + 1
    end
    return line, pos - lineStart + 1
end

-- Adds an error (language.md section 8.3). `info` carries component, path, message, hint, source,
-- severity and two streaming switches: `deferred` (reported only at stream end) and `unstable`
-- (caused by something that can still change while streaming).
local function report(ctx, code, node, info)
    if ctx.quiet > 0 then return end
    if not ctx.final and (ctx.pendingDepth > 0 or info.deferred or info.unstable) then return end
    local stmt = info.statement or ctx.stmt
    local statementId = stmt and stmt.name or nil
    local pos = node and node.p or nil
    local key = code .. "|" .. (statementId or "") .. "|" .. (pos or 0) .. "|" .. (info.path or "")
    local keys = ctx.errorKeys
    if keys[key] then return end
    keys[key] = true
    local line, col = lineCol(ctx, stmt, pos)
    local errors = ctx.errors
    errors[#errors + 1] = {
        source = info.source or "parser",
        code = code,
        statementId = statementId,
        component = info.component,
        path = info.path,
        message = info.message or code,
        hint = info.hint,
        severity = info.severity,
        line = line,
        col = col,
    }
end

-- ---------------------------------------------------------------------------------------------
-- Schema checks (docs/contracts.md section 3)

local DESCRIBE = {
    string = "a string", number = "a number", boolean = "a boolean", array = "a list [...]",
    object = "an object {...}", component = "a component", action = "an action", any = "a value",
}

local function describeSchema(schema)
    local kind = schema.kind
    if kind == "string" and schema.enum then
        local parts = {}
        for i = 1, #schema.enum do parts[i] = '"' .. formatNumber(schema.enum[i]) .. '"' end
        return "one of " .. concat(parts, ", ")
    end
    if kind == "number" and schema.integer then return "a whole number" end
    if kind == "anyOf" then
        local parts = {}
        for i = 1, #(schema.options or {}) do parts[i] = describeSchema(schema.options[i]) end
        return concat(parts, " or ")
    end
    return DESCRIBE[kind] or "a value"
end

local function describeValue(v)
    local t = Values.typeOf(v)
    if t == "string" then
        if #v > 24 then return 'the string "' .. sub(v, 1, 24) .. '..."' end
        return 'the string "' .. v .. '"'
    elseif t == "number" then
        return "the number " .. formatNumber(v)
    elseif t == "boolean" then
        return v and "true" or "false"
    elseif t == "component" then
        return "the component " .. tostring(v.type)
    elseif t == "array" then
        return "a list"
    end
    return (t == "object" and "an object") or (t == "action" and "an action") or t
end

local matches

-- Returns ok, soft, detail. `soft` marks a value-range failure (enum, bounds, format) as opposed
-- to a wrong type; soft checks wait for the stream to end.
matches = function(ctx, v, schema, depth)
    if not schema then return true end
    local kind = schema.kind
    if kind == nil or kind == "any" or kind == "action" then return true end
    depth = depth or 0
    if depth > 32 then return true end
    local t = type(v)
    if kind == "string" then
        if t ~= "string" then return false end
        local enum = schema.enum
        if enum then
            local found = false
            for i = 1, #enum do
                if enum[i] == v then
                    found = true
                    break
                end
            end
            if not found then return false, true end
        end
        if schema.const ~= nil and schema.const ~= v then return false, true end
        if schema.maxLength and #v > schema.maxLength then
            local _, chars = Values.decodeUtf8(v)
            if chars > schema.maxLength then
                return false, true, "longer than " .. formatNumber(schema.maxLength) .. " characters"
            end
        end
        if schema.minLength and schema.minLength > 0 then
            local _, chars = Values.decodeUtf8(v)
            if chars < schema.minLength then
                return false, true, "shorter than " .. formatNumber(schema.minLength) .. " characters"
            end
        end
        local format = schema.format
        if format then
            local formats = ctx.lib.formats
            local check = formats and formats[format]
            if type(check) == "function" then
                local ok, valid = pcall(check, v)
                if ok and not valid then return false, true, 'not a valid "' .. format .. '" value' end
            end
        end
        return true
    elseif kind == "number" then
        if t ~= "number" or v ~= v then return false end
        if schema.integer and (v ~= floor(v) or v == HUGE or v == -HUGE) then
            return false, true, "not a whole number"
        end
        if schema.minimum and v < schema.minimum then
            return false, true, "below the minimum " .. formatNumber(schema.minimum)
        end
        if schema.maximum and v > schema.maximum then
            return false, true, "above the maximum " .. formatNumber(schema.maximum)
        end
        return true
    elseif kind == "boolean" then
        return t == "boolean"
    elseif kind == "component" then
        return isNode(v)
    elseif kind == "array" then
        if not isArray(v) then return false end
        local items = schema.items
        if items then
            for i = 1, #v do
                local item = v[i]
                if item ~= NULL and not matches(ctx, item, items, depth + 1) then return false end
            end
        end
        if schema.maxItems and #v > schema.maxItems then return false, true end
        if schema.minItems and #v < schema.minItems then return false, true end
        return true
    elseif kind == "object" then
        if not isObject(v) then return false end
        local properties = schema.properties
        if properties then
            for key, propSchema in pairs(properties) do
                local field = v[key]
                if field ~= nil and field ~= NULL and not matches(ctx, field, propSchema, depth + 1) then
                    return false
                end
            end
        end
        local required = schema.required
        if required then
            for i = 1, #required do
                local field = v[required[i]]
                if field == nil or field == NULL then return false end
            end
        end
        return true
    elseif kind == "anyOf" then
        local options = schema.options
        if not options or #options == 0 then return true end
        local soft = false
        for i = 1, #options do
            local ok, optionSoft = matches(ctx, v, options[i], depth + 1)
            if ok then return true end
            if optionSoft then soft = true end
        end
        return false, soft
    end
    return true
end
Eval.matches = matches

local function acceptsNullItems(items)
    if not items then return true end
    local kind = items.kind
    if kind == nil or kind == "any" or kind == "component" or kind == "action" then return true end
    if kind == "anyOf" then
        local options = items.options or {}
        for i = 1, #options do
            if acceptsNullItems(options[i]) then return true end
        end
    end
    return false
end

local function arrayOption(schema)
    if schema.kind == "array" then return schema end
    if schema.kind == "anyOf" then
        local options = schema.options or {}
        for i = 1, #options do
            if options[i].kind == "array" then return options[i] end
        end
    end
    return nil
end

local function mismatchMessage(path, schema, v, detail)
    local message = 'field "' .. path .. '" expects ' .. describeSchema(schema) .. ", got " .. describeValue(v)
    if detail then message = message .. " (" .. detail .. ")" end
    return message
end

-- Checks an evaluated argument against a prop schema. Returns value, ok. Reports type-mismatch
-- itself so that list items can be dropped one by one (language.md section 8.4).
local function checkValue(ctx, v, schema, node, info)
    if not schema then return v, true end
    local listSchema = isArray(v) and arrayOption(schema) or nil
    if listSchema then
        local items = listSchema.items
        local nullsOk = acceptsNullItems(items)
        local out, n = {}, 0
        for i = 1, #v do
            local item = v[i]
            local ok, soft, detail = true, false, nil
            if item == NULL then
                ok = nullsOk
            elseif items then
                ok, soft, detail = matches(ctx, item, items)
            end
            if ok then
                n = n + 1
                out[n] = item
            else
                local itemPath = info.path .. "/" .. formatNumber(i - 1)
                report(ctx, "type-mismatch", node, {
                    component = info.component,
                    path = itemPath,
                    message = mismatchMessage(itemPath, items, item, detail),
                    hint = info.hint,
                    source = info.source,
                    deferred = soft or info.deferred,
                    unstable = info.unstable,
                })
            end
        end
        local maxItems = listSchema.maxItems
        if maxItems and n > maxItems then
            report(ctx, "type-mismatch", node, {
                component = info.component,
                path = info.path,
                message = 'field "' .. info.path .. '" holds ' .. formatNumber(n) .. " items, at most "
                    .. formatNumber(maxItems) .. " are allowed; the extra items were dropped",
                hint = info.hint,
                source = info.source,
                deferred = true,
                unstable = info.unstable,
            })
            for i = n, maxItems + 1, -1 do out[i] = nil end
        end
        local minItems = listSchema.minItems
        if minItems and n < minItems then
            report(ctx, "type-mismatch", node, {
                component = info.component,
                path = info.path,
                message = 'field "' .. info.path .. '" holds ' .. formatNumber(n) .. " items, at least "
                    .. formatNumber(minItems) .. " are required",
                hint = info.hint,
                source = info.source,
                deferred = true,
                unstable = info.unstable,
            })
            return nil, false
        end
        return array(out), true
    end
    local ok, soft, detail = matches(ctx, v, schema)
    if ok then return v, true end
    report(ctx, "type-mismatch", node, {
        component = info.component,
        path = info.path,
        message = mismatchMessage(info.path, schema, v, detail),
        hint = info.hint,
        source = info.source,
        deferred = soft or info.deferred,
        unstable = info.unstable,
    })
    return nil, false
end

local copyDefault
copyDefault = function(v, schema)
    if type(v) ~= "table" or v == NULL then return v end
    local items = schema and schema.kind == "array" and schema.items or nil
    local properties = schema and schema.kind == "object" and schema.properties or nil
    local out = {}
    for key, item in pairs(v) do
        out[key] = copyDefault(item, items or (properties and properties[key]) or nil)
    end
    -- Defaults written by the registry generator are plain Lua lists: an empty one is told apart
    -- from an empty object by the schema.
    if isArray(v) or v[1] ~= nil or (schema and schema.kind == "array" and next(v) == nil) then
        return array(out)
    end
    return out
end

-- ---------------------------------------------------------------------------------------------
-- Expression evaluation

local eval
local EVAL = {}

-- Loops over lists count toward the evaluation budget, so nested @Each/@Filter stay bounded.
local function charge(ctx, amount)
    local steps = ctx.steps + amount
    ctx.steps = steps
    if steps > ctx.maxSteps then
        limitError("steps", "the program needs more than " .. formatNumber(ctx.maxSteps) .. " evaluation steps")
    end
end

local DYNAMIC = { bin = true, un = true, tern = true, call = true, state = true, member = true, index = true, assign = true }

local function isLiteral(node)
    local k = node.k
    if k == "str" or k == "num" or k == "bool" or k == "null" then return true end
    if k == "arr" then
        for i = 1, #node.items do
            if not isLiteral(node.items[i]) then return false end
        end
        return true
    end
    if k == "obj" then
        for i = 1, #node.vals do
            if not isLiteral(node.vals[i]) then return false end
        end
        return true
    end
    return false
end

local function clean(v)
    if v == nil or v == DROPPED then return NULL end
    return v
end

-- Evaluates a sub-expression in a computed context (never returns the dropped marker).
local function evalData(ctx, node, path)
    local k = node.k
    if k == "str" or k == "num" or k == "bool" then return node.v end
    if k == "null" then return NULL end
    local v = eval(ctx, node, path, false)
    if v == nil or v == DROPPED then return NULL end
    return v
end

eval = function(ctx, node, path, vp)
    local k = node.k
    if k == "str" or k == "num" or k == "bool" then return node.v end
    if k == "null" then return NULL end
    local steps = ctx.steps + 1
    ctx.steps = steps
    if steps > ctx.maxSteps then
        limitError("steps", "the program needs more than " .. formatNumber(ctx.maxSteps) .. " evaluation steps")
    end
    local depth = ctx.evalDepth + 1
    if depth > MAX_EVAL_DEPTH then
        limitError("depth", "expressions and references are nested too deeply")
    end
    ctx.evalDepth = depth
    local v = EVAL[k](ctx, node, path, vp)
    ctx.evalDepth = depth - 1
    return v
end

EVAL.arr = function(ctx, node, path)
    local items = node.items
    local out, n = {}, 0
    for i = 1, #items do
        local item = items[i]
        local k = item.k
        local v
        if k == "str" or k == "num" or k == "bool" then
            v = item.v
        elseif k == "null" then
            v = NULL
        else
            v = eval(ctx, item, path .. ":" .. i, true)
        end
        if v ~= DROPPED and v ~= nil then
            n = n + 1
            out[n] = v
        end
    end
    return array(out)
end

EVAL.obj = function(ctx, node, path)
    local keys, vals = node.keys, node.vals
    local out = {}
    for i = 1, #keys do
        local key = keys[i]
        out[key] = evalData(ctx, vals[i], path .. "." .. key)
    end
    return out
end

local function lookupScope(ctx, name)
    local scope = ctx.scope
    while scope do
        if scope.name == name then return scope end
        scope = scope.parent
    end
    return nil
end

local MUTATION_IDLE = "idle"

EVAL.ref = function(ctx, node, path)
    local name = node.name
    local scope = ctx.scope and lookupScope(ctx, name)
    if scope then return scope.value end
    local stmt = ctx.stmts[name]
    if not stmt then
        ctx.unresolved[name] = true
        ctx.unstable = ctx.unstable + 1
        return DROPPED
    end
    if ctx.onStack[name] then
        -- A reference that closes a cycle is unresolved at that point.
        ctx.unresolved[name] = true
        return DROPPED
    end
    if stmt.pending then ctx.unstable = ctx.unstable + 1 end
    local kind = stmt.kind
    if kind == "mutation" then
        -- An interactive host ran it (OpenUI.mount): its latest { status, data, error }.
        local runs = ctx.mutationStates
        local stored = runs and runs[name]
        if stored ~= nil then return stored end
        return { status = MUTATION_IDLE, data = NULL, error = NULL }
    end
    if ctx.defaultsMode > 0 and kind == "query" then return NULL end
    local ast = stmt.ast
    if kind == "query" then
        -- The host ran this query: its latest result (FrameCraft extension, see runQueries).
        local results = ctx.queryResults
        local stored = results and results[name]
        if stored ~= nil then return stored end
        -- No query has returned yet: a reference reads the defaults (third argument).
        ast = ast.args[3]
        if not ast then return NULL end
    end
    local savedStmt, savedScope = ctx.stmt, ctx.scope
    ctx.stmt, ctx.scope = stmt, nil
    ctx.onStack[name] = true
    if stmt.pending then ctx.pendingDepth = ctx.pendingDepth + 1 end
    local v = eval(ctx, ast, path, kind ~= "query")
    if stmt.pending then ctx.pendingDepth = ctx.pendingDepth - 1 end
    ctx.onStack[name] = nil
    ctx.stmt, ctx.scope = savedStmt, savedScope
    if v == nil then return NULL end
    if kind == "value" and getmetatable(v) == NODE_MT and v.statementId == nil then
        v.statementId = name
    end
    return v
end

EVAL.state = function(ctx, node)
    local v = ctx.state[node.name]
    if v == nil then return NULL end
    return v
end

EVAL.assign = function(ctx, node, path)
    -- `$name = expression` inside an expression is the runtime's two-way binding form. This
    -- runtime evaluates the right side and never writes state from an expression.
    return evalData(ctx, node.value, path)
end

EVAL.un = function(ctx, node, path)
    local v = evalData(ctx, node.e, path)
    if node.op == "!" then return not truthy(v) end
    local n = -toNumber(v)
    if n == 0 then return 0 end
    return n
end

local function memberOf(v, key)
    if isArray(v) then
        local index = find(key, "^[0-9]+$") and tonumber(key)
        if index then
            local item = v[index + 1]
            if item == nil then return NULL end
            return item
        end
        if key == "length" then return #v end
        return NULL
    end
    if isObject(v) then
        local field = v[key]
        if field == nil then return NULL end
        return field
    end
    return NULL
end

local function memberAccess(v, key)
    if isArray(v) then
        if key == "length" then return #v end
        -- Pluck: the field from every element, null where it is missing.
        local out = {}
        for i = 1, #v do out[i] = memberOf(v[i], key) end
        return array(out)
    end
    return memberOf(v, key)
end

local function fieldPath(v, path)
    if path == "" then return v end
    if not find(path, ".", 1, true) then return memberOf(v, path) end
    local start = 1
    while true do
        local dot = find(path, ".", start, true)
        v = memberOf(v, sub(path, start, (dot or (#path + 1)) - 1))
        if not dot or v == NULL then return v end
        start = dot + 1
    end
end

EVAL.member = function(ctx, node, path)
    local o = evalData(ctx, node.o, path)
    if isArray(o) then charge(ctx, #o) end
    return memberAccess(o, node.field)
end

EVAL.index = function(ctx, node, path)
    local o = evalData(ctx, node.o, path)
    local i = evalData(ctx, node.i, path .. "~i")
    if o == NULL or i == NULL then return NULL end
    if isArray(o) then
        local n = i
        if type(n) == "string" then n = stringToNumber(n) end
        if type(n) ~= "number" or n ~= floor(n) or n < 0 then return NULL end
        local item = o[n + 1]
        if item == nil then return NULL end
        return item
    end
    if isObject(o) then
        local key = i
        if type(key) == "number" then
            key = formatNumber(key)
        elseif type(key) ~= "string" then
            key = toText(key)
        end
        local field = o[key]
        if field == nil then return NULL end
        return field
    end
    return NULL
end

EVAL.bin = function(ctx, node, path)
    local op = node.op
    if op == "&&" then
        local l = eval(ctx, node.l, path, false)
        if not truthy(l == DROPPED and NULL or l) then return clean(l) end
        return clean(eval(ctx, node.r, path, false))
    elseif op == "||" then
        local l = eval(ctx, node.l, path, false)
        if l ~= DROPPED and truthy(l) then return l end
        return clean(eval(ctx, node.r, path, false))
    end
    local l = evalData(ctx, node.l, path .. "~l")
    local r = evalData(ctx, node.r, path .. "~r")
    if op == "+" then
        if type(l) == "string" or type(r) == "string" then
            local a, b = joinText(l), joinText(r)
            if #a + #b > ctx.maxText then
                limitError("text", "a string grows beyond " .. formatNumber(ctx.maxText) .. " bytes")
            end
            return a .. b
        end
        return toNumber(l) + toNumber(r)
    elseif op == "-" then
        return toNumber(l) - toNumber(r)
    elseif op == "*" then
        local n = toNumber(l) * toNumber(r)
        if n ~= n then return 0 end
        return n
    elseif op == "/" then
        local d = toNumber(r)
        if d == 0 then return 0 end
        local n = toNumber(l) / d
        if n ~= n then return 0 end
        return n
    elseif op == "%" then
        local d = toNumber(r)
        if d == 0 then return 0 end
        local a = toNumber(l)
        if a == HUGE or a == -HUGE then return 0 end
        if d == HUGE or d == -HUGE then return a end
        return fmod(a, d)
    elseif op == "==" then
        return looseEquals(l, r)
    elseif op == "!=" then
        return not looseEquals(l, r)
    elseif op == ">" then
        return toNumber(l) > toNumber(r)
    elseif op == "<" then
        return toNumber(l) < toNumber(r)
    elseif op == ">=" then
        return toNumber(l) >= toNumber(r)
    elseif op == "<=" then
        return toNumber(l) <= toNumber(r)
    end
    return NULL
end

EVAL.tern = function(ctx, node, path)
    local c = evalData(ctx, node.c, path .. "~c")
    local v
    if truthy(c) then
        v = eval(ctx, node.a, path, false)
    else
        v = eval(ctx, node.b, path, false)
    end
    return v
end

-- ---------------------------------------------------------------------------------------------
-- Components

local function makeAction(steps)
    return setmetatable({ actions = array(steps) }, ACTION_MT)
end

local function collectActions(v, steps, depth)
    if isAction(v) then
        local list = v.actions
        for i = 1, #list do steps[#steps + 1] = list[i] end
    elseif isArray(v) and depth < 8 then
        for i = 1, #v do collectActions(v[i], steps, depth + 1) end
    end
end

local function evalActionForm(ctx, node, path)
    if ctx.defaultsMode > 0 then
        ctx.defaultTainted = true
        return NULL
    end
    local steps = {}
    local args = node.args
    for i = 1, #args do
        collectActions(evalData(ctx, args[i], path .. "~" .. formatNumber(i)), steps, 0)
    end
    return makeAction(steps)
end

EVAL.comp = function(ctx, node, path, vp)
    local name = node.name
    if name == "Action" then return evalActionForm(ctx, node, path) end
    if name == "Query" or name == "Mutation" then
        if vp then
            report(ctx, "inline-reserved", node, {
                message = name .. "(...) is only valid as the whole right side of a statement",
                hint = "Write it as its own statement, for example: data = " .. name .. "(...), then reference data",
            })
            return DROPPED
        end
        return NULL
    end
    local lib = ctx.lib
    local def = lib.components and lib.components[name]
    if not def then
        report(ctx, "unknown-component", node, {
            component = name,
            message = 'unknown component "' .. name .. '"',
            hint = "Available components: " .. componentNames(lib),
        })
        if vp then return DROPPED end
        return NULL
    end
    local compDepth = ctx.compDepth + 1
    if compDepth > ctx.maxDepth then
        limitError("depth", "components are nested deeper than " .. formatNumber(ctx.maxDepth) .. " levels")
    end
    ctx.compDepth = compDepth
    local defs = def.props or {}
    local args = node.args
    local props = {}
    local valid = true
    local hint = nil
    for i = 1, #defs do
        local prop = defs[i]
        local pname = prop.name
        local arg = args[i]
        local value = nil
        local unstableBefore = ctx.unstable
        local dropped = false
        local checked = false
        if arg then
            if prop.binding and arg.k == "state" then
                local current = ctx.state[arg.name]
                if current == nil then current = NULL end
                value = setmetatable({ ["$binding"] = arg.name, value = current }, BINDING_MT)
                checked = true
            else
                value = eval(ctx, arg, path .. "/" .. pname, true)
                if value == DROPPED then
                    dropped = true
                    value = NULL
                end
            end
        end
        local unstable = ctx.unstable ~= unstableBefore
        if value == nil or value == NULL then
            if prop.default ~= nil then
                props[pname] = copyDefault(prop.default, prop.schema)
            elseif prop.required then
                hint = hint or signatureHint(name, defs)
                local fieldPath_ = "/" .. pname
                if arg then
                    report(ctx, "null-required", arg, {
                        component = name,
                        path = fieldPath_,
                        message = 'required field "' .. fieldPath_ .. '" is null',
                        hint = hint,
                        source = DYNAMIC[arg.k] and "runtime" or "parser",
                        unstable = unstable or dropped and not ctx.final,
                    })
                else
                    report(ctx, "missing-required", node, {
                        component = name,
                        path = fieldPath_,
                        message = 'missing required field "' .. fieldPath_ .. '"',
                        hint = hint,
                    })
                end
                valid = false
            end
        elseif checked then
            props[pname] = value
        else
            hint = hint or signatureHint(name, defs)
            local checkedValue, ok = checkValue(ctx, value, prop.schema, arg, {
                component = name,
                path = "/" .. pname,
                hint = hint,
                source = DYNAMIC[arg.k] and "runtime" or "parser",
                unstable = unstable,
            })
            if ok then
                props[pname] = checkedValue
            elseif prop.default ~= nil then
                props[pname] = copyDefault(prop.default, prop.schema)
            elseif prop.required then
                valid = false
            end
        end
    end
    if #args > #defs then
        report(ctx, "excess-args", args[#defs + 1], {
            component = name,
            message = name .. " takes " .. formatNumber(#defs) .. " arguments, got " .. formatNumber(#args)
                .. "; the extra arguments were dropped",
            hint = hint or signatureHint(name, defs),
        })
    end
    ctx.compDepth = compDepth - 1
    if not valid then
        if vp then return DROPPED end
        return NULL
    end
    local count = ctx.nodeCount + 1
    if count > ctx.maxNodes then
        limitError("nodes", "the program renders more than " .. formatNumber(ctx.maxNodes) .. " components")
    end
    ctx.nodeCount = count
    return setmetatable({ type = name, props = props, path = path }, NODE_MT)
end

-- ---------------------------------------------------------------------------------------------
-- Built-in functions (language.md section 3.4)

local BUILTINS = {}


local function argValue(ctx, node, path, i)
    local a = node.args[i]
    if not a then return NULL end
    return evalData(ctx, a, path .. "~" .. formatNumber(i))
end

BUILTINS.Count = function(ctx, node, path)
    local v = argValue(ctx, node, path, 1)
    if isArray(v) then return #v end
    return 0
end

BUILTINS.First = function(ctx, node, path)
    local v = argValue(ctx, node, path, 1)
    if isArray(v) and #v > 0 then return v[1] end
    return NULL
end

BUILTINS.Last = function(ctx, node, path)
    local v = argValue(ctx, node, path, 1)
    if isArray(v) and #v > 0 then return v[#v] end
    return NULL
end

BUILTINS.Sum = function(ctx, node, path)
    local v = argValue(ctx, node, path, 1)
    if isArray(v) then charge(ctx, #v) end
    if not isArray(v) then return 0 end
    local total = 0
    for i = 1, #v do total = total + toNumber(v[i]) end
    return total
end

BUILTINS.Avg = function(ctx, node, path)
    local v = argValue(ctx, node, path, 1)
    if isArray(v) then charge(ctx, #v) end
    if not isArray(v) or #v == 0 then return 0 end
    local total = 0
    for i = 1, #v do total = total + toNumber(v[i]) end
    return total / #v
end

BUILTINS.Min = function(ctx, node, path)
    local v = argValue(ctx, node, path, 1)
    if isArray(v) then charge(ctx, #v) end
    if not isArray(v) or #v == 0 then return 0 end
    local best = toNumber(v[1])
    for i = 2, #v do
        local n = toNumber(v[i])
        if n < best then best = n end
    end
    return best
end

BUILTINS.Max = function(ctx, node, path)
    local v = argValue(ctx, node, path, 1)
    if isArray(v) then charge(ctx, #v) end
    if not isArray(v) or #v == 0 then return 0 end
    local best = toNumber(v[1])
    for i = 2, #v do
        local n = toNumber(v[i])
        if n > best then best = n end
    end
    return best
end

local FILTER_OPS = {
    ["=="] = function(a, b) return looseEquals(a, b) end,
    ["!="] = function(a, b) return not looseEquals(a, b) end,
    [">"] = function(a, b) return toNumber(a) > toNumber(b) end,
    ["<"] = function(a, b) return toNumber(a) < toNumber(b) end,
    [">="] = function(a, b) return toNumber(a) >= toNumber(b) end,
    ["<="] = function(a, b) return toNumber(a) <= toNumber(b) end,
    contains = function(a, b) return find(joinText(a), joinText(b), 1, true) ~= nil end,
}

BUILTINS.Filter = function(ctx, node, path)
    local list = argValue(ctx, node, path, 1)
    if not isArray(list) then return array({}) end
    local field = argValue(ctx, node, path, 2)
    local op = argValue(ctx, node, path, 3)
    local value = argValue(ctx, node, path, 4)
    if op == NULL then op = "==" end
    local test = type(op) == "string" and FILTER_OPS[op] or nil
    local out, n = {}, 0
    if not test then return array(out) end
    field = joinText(field)
    charge(ctx, #list)
    for i = 1, #list do
        local item = list[i]
        if test(fieldPath(item, field), value) then
            n = n + 1
            out[n] = item
        end
    end
    return array(out)
end

local function numericKey(v)
    if type(v) == "number" then
        if v ~= v then return nil end
        return v
    end
    if type(v) == "string" and find(v, "%S") then return stringToNumber(v) end
    return nil
end

local function sortCompare(a, b)
    local na, nb = numericKey(a), numericKey(b)
    if na and nb then
        if na == nb then return 0 end
        return na < nb and -1 or 1
    end
    return Values.localeCompare(joinText(a), joinText(b))
end

-- Stable merge sort; `before(a, b)` is true when a must come before b.
local function stableSort(list, keys, descending)
    local n = #list
    local order = {}
    for i = 1, n do order[i] = i end
    local buffer = {}
    local width = 1
    while width < n do
        local i = 1
        while i <= n do
            local mid = i + width
            local stop = i + 2 * width
            if mid > n + 1 then mid = n + 1 end
            if stop > n + 1 then stop = n + 1 end
            local l, r, k = i, mid, i
            while l < mid and r < stop do
                local c = sortCompare(keys[order[l]], keys[order[r]])
                if descending then c = -c end
                if c <= 0 then
                    buffer[k] = order[l]
                    l = l + 1
                else
                    buffer[k] = order[r]
                    r = r + 1
                end
                k = k + 1
            end
            while l < mid do
                buffer[k] = order[l]
                l = l + 1
                k = k + 1
            end
            while r < stop do
                buffer[k] = order[r]
                r = r + 1
                k = k + 1
            end
            i = stop
        end
        order, buffer = buffer, order
        width = width * 2
    end
    local out = {}
    for i = 1, n do out[i] = list[order[i]] end
    return array(out)
end

BUILTINS.Sort = function(ctx, node, path)
    local list = argValue(ctx, node, path, 1)
    local field = argValue(ctx, node, path, 2)
    local direction = argValue(ctx, node, path, 3)
    if not isArray(list) then return list end
    field = joinText(field)
    charge(ctx, #list * 8)
    local keys = {}
    for i = 1, #list do keys[i] = fieldPath(list[i], field) end
    return stableSort(list, keys, direction == "desc")
end

local mapNumbers
mapNumbers = function(v, fn, depth)
    if isArray(v) and depth < 32 then
        local out = {}
        for i = 1, #v do out[i] = mapNumbers(v[i], fn, depth + 1) end
        return array(out)
    end
    return fn(toNumber(v))
end

BUILTINS.Round = function(ctx, node, path)
    local v = argValue(ctx, node, path, 1)
    if isArray(v) then charge(ctx, #v) end
    local decimals = toNumber(argValue(ctx, node, path, 2))
    return mapNumbers(v, function(n) return Values.round(n, decimals) end, 0)
end

BUILTINS.Abs = function(ctx, node, path)
    return mapNumbers(argValue(ctx, node, path, 1), abs, 0)
end

BUILTINS.Floor = function(ctx, node, path)
    return mapNumbers(argValue(ctx, node, path, 1), function(n)
        if n == HUGE or n == -HUGE then return n end
        return floor(n) + 0.0
    end, 0)
end

BUILTINS.Ceil = function(ctx, node, path)
    return mapNumbers(argValue(ctx, node, path, 1), function(n)
        if n == HUGE or n == -HUGE then return n end
        return ceil(n) + 0.0
    end, 0)
end

BUILTINS.Each = function(ctx, node, path)
    local args = node.args
    local list = argValue(ctx, node, path, 1)
    local out, n = {}, 0
    if not isArray(list) then return array(out) end
    local nameNode, template = args[2], args[3]
    if not nameNode or not template then return array(out) end
    local var
    if nameNode.k == "ref" then
        var = nameNode.name
    else
        var = evalData(ctx, nameNode, path .. "~2")
    end
    if type(var) ~= "string" or var == "" then return array(out) end
    charge(ctx, #list)
    local saved = ctx.scope
    for i = 1, #list do
        ctx.scope = { name = var, value = list[i], parent = saved }
        local v = eval(ctx, template, path .. "@" .. i, true)
        if v ~= DROPPED and v ~= nil then
            n = n + 1
            out[n] = v
        end
    end
    ctx.scope = saved
    return array(out)
end

-- ---------------------------------------------------------------------------------------------
-- Actions (language.md section 6.3)

local ACTIONS = {}

ACTIONS.Action = evalActionForm

ACTIONS.Set = function(ctx, node, path)
    local target = node.args[1]
    if not target or (target.k ~= "state" and target.k ~= "assign") then return NULL end
    local value = argValue(ctx, node, path, 2)
    return makeAction({ { action = "Set", args = array({ target.name, value }) } })
end

ACTIONS.Reset = function(ctx, node)
    local names, n = {}, 0
    for i = 1, #node.args do
        local target = node.args[i]
        if target.k == "state" then
            n = n + 1
            names[n] = target.name
        end
    end
    return makeAction({ { action = "Reset", args = array(names) } })
end

ACTIONS.Run = function(ctx, node)
    local target = node.args[1]
    if not target or (target.k ~= "ref" and target.k ~= "state") then return NULL end
    return makeAction({ { action = "Run", args = array({ target.name }) } })
end

ACTIONS.ToAssistant = function(ctx, node, path)
    local args = { argValue(ctx, node, path, 1) }
    if node.args[2] then args[2] = argValue(ctx, node, path, 2) end
    return makeAction({ { action = "ToAssistant", args = array(args) } })
end

ACTIONS.OpenUrl = function(ctx, node, path)
    return makeAction({ { action = "OpenUrl", args = array({ argValue(ctx, node, path, 1) }) } })
end

-- Checks the arguments of a custom function or action against its params. Returns the values by
-- position and by name, plus `invalid` (the call must not run) and `anyInvalid`.
local function checkCallArgs(ctx, node, path, name, params)
    local args = node.args
    local byName, byPos = {}, {}
    local invalid, anyInvalid = false, false
    local hint = signatureHint("@" .. name, params)
    for i = 1, #params do
        local param = params[i]
        local pname = param.name
        local a = args[i]
        local fieldPath_ = "/" .. pname
        local value = nil
        if a then value = evalData(ctx, a, path .. "~" .. formatNumber(i)) end
        if value == nil or value == NULL then
            if param.default ~= nil then
                value = copyDefault(param.default, param.schema)
            elseif param.required then
                invalid = true
                if not a then
                    report(ctx, "missing-required", node, {
                        path = fieldPath_,
                        message = 'missing required argument "' .. fieldPath_ .. '" of @' .. name,
                        hint = hint,
                        deferred = true,
                    })
                elseif a.k == "null" then
                    report(ctx, "null-required", a, {
                        path = fieldPath_,
                        message = 'required argument "' .. fieldPath_ .. '" of @' .. name .. " is null",
                        hint = hint,
                        deferred = true,
                    })
                end
                -- A required argument that is null only at run time makes the call null, silently.
            end
        elseif not matches(ctx, value, param.schema) then
            anyInvalid = true
            local literal = isLiteral(a)
            report(ctx, literal and "type-mismatch" or "runtime-error", a, {
                path = fieldPath_,
                message = 'argument "' .. fieldPath_ .. '" of @' .. name .. " expects "
                    .. describeSchema(param.schema or {}) .. ", got " .. describeValue(value),
                hint = hint,
                source = literal and "parser" or "runtime",
                deferred = true,
            })
            if param.default ~= nil then
                value = copyDefault(param.default, param.schema)
            else
                value = nil
                if param.required then invalid = true end
            end
        end
        if value ~= nil then byName[pname] = value end
        byPos[i] = value == nil and NULL or value
    end
    if #args > #params then
        report(ctx, "excess-args", args[#params + 1], {
            message = "@" .. name .. " takes " .. formatNumber(#params) .. " arguments, got "
                .. formatNumber(#args) .. "; the extra arguments were dropped",
            hint = hint,
            deferred = true,
        })
    end
    return byName, byPos, invalid, anyInvalid
end

local function callCustomFunction(ctx, node, path, name, def)
    if ctx.defaultsMode > 0 then
        ctx.defaultTainted = true
        return NULL
    end
    local byName, _, invalid = checkCallArgs(ctx, node, path, name, def.params or {})
    if invalid then return NULL end
    local impl = ctx.functions and ctx.functions[name]
    if type(impl) ~= "function" then
        report(ctx, "runtime-error", node, {
            source = "runtime",
            message = "@" .. name .. " has no implementation in this host",
            deferred = true,
        })
        return NULL
    end
    local ok, result = pcall(impl, byName)
    if not ok then
        report(ctx, "runtime-error", node, {
            source = "runtime",
            message = "@" .. name .. " failed: " .. tostring(result),
            deferred = true,
        })
        return NULL
    end
    if result == nil then result = NULL end
    if result ~= NULL and def.returns and not matches(ctx, result, def.returns) then
        report(ctx, "runtime-error", node, {
            source = "runtime",
            message = "@" .. name .. " returned " .. describeValue(result) .. ", expected "
                .. describeSchema(def.returns),
            deferred = true,
        })
        return NULL
    end
    return result
end

local function callCustomAction(ctx, node, path, name, def)
    if ctx.defaultsMode > 0 then
        ctx.defaultTainted = true
        return NULL
    end
    local params = def.params or {}
    local _, byPos, invalid, anyInvalid = checkCallArgs(ctx, node, path, name, params)
    -- Any invalid argument, even an optional one with a default, makes the action do nothing.
    if invalid or anyInvalid then return NULL end
    local args = {}
    local last = 0
    for i = 1, #params do
        args[i] = byPos[i]
        if byPos[i] ~= NULL then last = i end
    end
    for i = #params, last + 1, -1 do args[i] = nil end
    return makeAction({ { action = name, args = array(args) } })
end

EVAL.call = function(ctx, node, path)
    local name = node.name
    local builtin = BUILTINS[name]
    if builtin then return builtin(ctx, node, path) end
    local action = ACTIONS[name]
    if action then
        if ctx.defaultsMode > 0 then
            ctx.defaultTainted = true
            return NULL
        end
        return action(ctx, node, path)
    end
    local lib = ctx.lib
    local fn = lib.functions and lib.functions[name]
    if fn then return callCustomFunction(ctx, node, path, name, fn) end
    local act = lib.actions and lib.actions[name]
    if act then return callCustomAction(ctx, node, path, name, act) end
    -- unknown-function is reported by the static pass; the call evaluates to null.
    return NULL
end

-- ---------------------------------------------------------------------------------------------
-- Static analysis: reachability, unresolved names, unknown functions, state names

local walk

local function visit(an, name)
    local stmt = an.stmts[name]
    if not stmt then
        an.unresolved[name] = true
        return
    end
    if an.onStack[name] then
        an.unresolved[name] = true
        return
    end
    if an.reach[name] then return end
    an.reach[name] = true
    an.onStack[name] = true
    local saved = an.current
    an.current = stmt
    walk(an, stmt.ast, nil)
    an.current = saved
    an.onStack[name] = nil
end

local function walkList(an, list, scope)
    for i = 1, #list do walk(an, list[i], scope) end
end

walk = function(an, node, scope)
    local k = node.k
    if k == "ref" then
        local name = node.name
        local s = scope
        while s do
            if s.name == name then return end
            s = s.parent
        end
        if an.follow then visit(an, name) end
    elseif k == "state" then
        an.stateNames[node.name] = true
    elseif k == "assign" then
        an.stateNames[node.name] = true
        walk(an, node.value, scope)
    elseif k == "arr" then
        walkList(an, node.items, scope)
    elseif k == "obj" then
        walkList(an, node.vals, scope)
    elseif k == "comp" then
        walkList(an, node.args, scope)
    elseif k == "call" then
        local name = node.name
        local args = node.args
        if name == "Each" and args[2] and args[3] then
            walk(an, args[1], scope)
            local var = args[2]
            local varName = (var.k == "str" and var.v) or (var.k == "ref" and var.name) or nil
            if varName then
                walk(an, args[3], { name = varName, parent = scope })
            else
                walk(an, args[3], scope)
            end
            return
        end
        if an.follow and not RESERVED_FUNCTIONS[name] then
            local lib = an.ctx.lib
            if not (lib.functions and lib.functions[name]) and not (lib.actions and lib.actions[name]) then
                local ctx = an.ctx
                local savedPending = ctx.pendingDepth
                ctx.pendingDepth = an.current and an.current.pending and 1 or 0
                report(ctx, "unknown-function", node, {
                    statement = an.current,
                    message = "unknown function @" .. name,
                    hint = "Available functions: " .. functionNames(lib),
                })
                ctx.pendingDepth = savedPending
            end
        end
        walkList(an, args, scope)
    elseif k == "un" then
        walk(an, node.e, scope)
    elseif k == "bin" then
        walk(an, node.l, scope)
        walk(an, node.r, scope)
    elseif k == "tern" then
        walk(an, node.c, scope)
        walk(an, node.a, scope)
        walk(an, node.b, scope)
    elseif k == "member" then
        walk(an, node.o, scope)
    elseif k == "index" then
        walk(an, node.o, scope)
        walk(an, node.i, scope)
    end
end

-- Names of the statements reachable from `entryName` plus every query, mutation and state
-- statement (those are never orphans). Used for orphans and for the edit merge.
local function analyze(ctx, stmts, order, entryName)
    local an = {
        ctx = ctx, stmts = stmts, reach = {}, onStack = {}, unresolved = {}, stateNames = {},
        follow = true, current = nil,
    }
    if entryName then visit(an, entryName) end
    for i = 1, #order do
        local stmt = stmts[order[i]]
        if stmt and stmt.kind ~= "value" then visit(an, stmt.name) end
    end
    return an
end

function Eval.reachable(stmts, order, entryName)
    local ctx = { quiet = 1, final = true, pendingDepth = 0, lib = {}, errors = {}, errorKeys = {} }
    return analyze(ctx, stmts, order, entryName).reach
end

-- ---------------------------------------------------------------------------------------------
-- The update pass

local function emptyResult()
    return {
        root = nil,
        errors = {},
        unresolved = {},
        orphans = {},
        statements = {},
        state = {},
        incomplete = false,
        finished = false,
        fatal = false,
        nodeCount = 0,
        unsupported = {},
    }
end
Eval.emptyResult = emptyResult

local function countNodes(v, depth)
    if type(v) ~= "table" or v == NULL or depth > 200 then return 0 end
    local mt = getmetatable(v)
    local total = 0
    if mt == NODE_MT then
        total = 1
        for _, value in pairs(v.props) do total = total + countNodes(value, depth + 1) end
    elseif mt == ACTION_MT or mt == BINDING_MT then
        return 0
    elseif isArray(v) then
        for i = 1, #v do total = total + countNodes(v[i], depth + 1) end
    else
        for _, value in pairs(v) do total = total + countNodes(value, depth + 1) end
    end
    return total
end

-- Query statements against the library's tools (FrameCraft extension, docs/contracts.md section
-- 4). Only when the library declares tools: unknown tools and bad arguments are errors, and when
-- the stream has ended each valid query is listed with its evaluated arguments, so a host can run
-- it and hand the result back (Session:setQueryResult). Arguments that read state or another
-- query's result are evaluated with the current values.
local function checkQueries(ctx, stmts, order, result)
    local tools = ctx.lib.tools
    local list = {}
    result.queries = list
    for i = 1, #order do
        local stmt = stmts[order[i]]
        if stmt and stmt.kind == "query" and not stmt.pending then
            local args = stmt.ast.args or {}
            ctx.stmt = stmt
            local toolNode = args[1]
            local tool = toolNode and evalData(ctx, toolNode, stmt.name .. "~1") or NULL
            local def = type(tool) == "string" and tools[tool] or nil
            if not def then
                report(ctx, "tool-not-found", toolNode or stmt.ast, {
                    message = type(tool) == "string" and ('unknown query "' .. tool .. '"')
                        or "the first argument of Query must be the query name as a string",
                    hint = "Available queries: " .. concat(sortedKeys(tools), ", "),
                    deferred = true,
                })
            else
                local argNode = args[2]
                local values = argNode and evalData(ctx, argNode, stmt.name .. "~2") or {}
                local ok = true
                if values == NULL then values = {} end
                if not isObject(values) or isArray(values) then
                    ok = false
                    report(ctx, "type-mismatch", argNode, {
                        path = "args",
                        message = "the second argument of Query must be an object {...}",
                        hint = "For example: " .. stmt.name .. ' = Query("' .. tool .. '", {}, {rows: []})',
                        deferred = true,
                    })
                end
                local params = def.args or {}
                local known = {}
                for j = 1, #params do
                    local param = params[j]
                    known[param.name] = true
                    local v = ok and values[param.name] or nil
                    if ok and (v == nil or v == NULL) then
                        if param.required then
                            ok = false
                            report(ctx, "missing-required", argNode or stmt.ast, {
                                path = "args/" .. param.name,
                                message = 'query "' .. tool .. '" needs the argument "' .. param.name .. '"',
                                deferred = true,
                            })
                        end
                    elseif ok then
                        local good, _, detail = matches(ctx, v, param.schema)
                        if not good then
                            ok = false
                            report(ctx, "type-mismatch", argNode, {
                                path = "args/" .. param.name,
                                message = mismatchMessage("args/" .. param.name, param.schema, v, detail),
                                deferred = true,
                            })
                        end
                    end
                end
                if ok then
                    for key in pairs(values) do
                        if not known[key] then
                            ok = false
                            report(ctx, "unknown-prop", argNode, {
                                path = "args/" .. tostring(key),
                                message = 'query "' .. tool .. '" has no argument "' .. tostring(key) .. '"',
                                deferred = true,
                            })
                        end
                    end
                end
                local refresh = args[4] and evalData(ctx, args[4], stmt.name .. "~4") or NULL
                if ok and ctx.final then
                    list[#list + 1] = {
                        statementId = stmt.name,
                        tool = tool,
                        args = values,
                        refreshSeconds = type(refresh) == "number" and refresh or nil,
                    }
                end
            end
            ctx.stmt = nil
        end
    end
end

-- Interactive sessions (OpenUI.mount, docs/contracts.md section 4): once the stream has ended,
-- lists every Mutation statement, and every Query statement when the library has no `tools`
-- catalog (checkQueries lists them otherwise), with the tool name and the arguments evaluated with
-- the current state. Nothing is checked here: the host's tool map decides at run time whether a
-- tool exists, and a missing one fails the run (language.md section 6.4), not the parse.
local function listHostTools(ctx, stmts, order, result, listQueries)
    local queries, mutations = result.queries or {}, {}
    result.queries, result.mutations = queries, mutations
    if not ctx.final then return end
    ctx.quiet = ctx.quiet + 1
    for i = 1, #order do
        local stmt = stmts[order[i]]
        local kind = stmt and not stmt.pending and stmt.kind
        if kind == "mutation" or (kind == "query" and listQueries) then
            local args = stmt.ast.args or {}
            ctx.stmt = stmt
            local tool = args[1] and evalData(ctx, args[1], stmt.name .. "~1") or NULL
            local values = args[2] and evalData(ctx, args[2], stmt.name .. "~2") or NULL
            local refresh = NULL
            if kind == "query" and args[4] then refresh = evalData(ctx, args[4], stmt.name .. "~4") end
            ctx.stmt = nil
            if values == NULL then values = {} end
            if type(tool) == "string" and isObject(values) and not isArray(values) then
                local entry = { statementId = stmt.name, tool = tool, args = values }
                if kind == "query" then
                    entry.refreshSeconds = type(refresh) == "number" and refresh or nil
                    queries[#queries + 1] = entry
                else
                    mutations[#mutations + 1] = entry
                end
            end
        end
    end
    ctx.quiet = ctx.quiet - 1
end

-- input: library, stmts (name -> statement), order (names, first occurrence order), final,
-- limits, functions, userState, text, incomplete, hasText, invalid (list of dropped statements),
-- queryResults (statement name -> result value; only when the host runs queries), hostTools
-- (the host runs queries and mutations: OpenUI.mount) and mutationStates (statement name ->
-- { status, data, error }).
function Eval.run(input)
    local lib = input.library or {}
    local limits = input.limits or DEFAULT_LIMITS
    local stmts, order = input.stmts, input.order
    local final = input.final and true or false
    local result = emptyResult()
    result.finished = final
    result.incomplete = input.incomplete and true or false

    local ctx = {
        lib = lib,
        stmts = stmts,
        final = final,
        functions = input.functions,
        text = input.text,
        state = {},
        errors = result.errors,
        errorKeys = {},
        unresolved = {},
        onStack = {},
        scope = nil,
        stmt = nil,
        quiet = 0,
        pendingDepth = 0,
        unstable = 0,
        defaultsMode = 0,
        defaultTainted = false,
        queryResults = input.queryResults,
        mutationStates = input.mutationStates,
        nodeCount = 0,
        compDepth = 0,
        evalDepth = 0,
        steps = 0,
        maxNodes = limits.maxNodes or DEFAULT_LIMITS.maxNodes,
        maxDepth = limits.maxDepth or DEFAULT_LIMITS.maxDepth,
        maxSteps = limits.maxEvalSteps or DEFAULT_LIMITS.maxEvalSteps,
        maxText = limits.maxSourceBytes or DEFAULT_LIMITS.maxSourceBytes,
    }

    for i = 1, #order do result.statements[i] = order[i] end

    -- Statements that had the `name =` shape but no parseable expression were dropped.
    local invalid = input.invalid
    if invalid then
        for i = 1, #invalid do
            local bad = invalid[i]
            result.errors[#result.errors + 1] = {
                source = "parser",
                code = "invalid-statement",
                statementId = bad.name,
                message = 'statement "' .. bad.name .. '" has no valid expression after "=" and was dropped',
                hint = "Write name = expression on one line, for example: title = Text(\"Hello\")",
                line = bad.line,
                col = 1,
            }
        end
    end

    -- Entry (language.md section 2.2).
    local entryName, fallback = nil, false
    if stmts.root then
        entryName = "root"
    elseif lib.root then
        for i = 1, #order do
            local stmt = stmts[order[i]]
            if stmt and stmt.kind == "value" and stmt.ast.k == "comp" and stmt.ast.name == lib.root then
                entryName, fallback = stmt.name, true
                break
            end
        end
    end

    -- Static pass.
    local an = analyze(ctx, stmts, order, entryName)
    for name in pairs(an.unresolved) do ctx.unresolved[name] = true end
    if entryName then
        local orphans = result.orphans
        for i = 1, #order do
            local name = order[i]
            local stmt = stmts[name]
            if stmt and stmt.kind == "value" and not an.reach[name] then
                orphans[#orphans + 1] = name
            end
        end
        sort(orphans)
    end
    -- State names used by statements the entry does not reach.
    an.follow = false
    for i = 1, #order do
        local name = order[i]
        local stmt = stmts[name]
        if stmt and not an.reach[name] then walk(an, stmt.ast, nil) end
    end

    -- Unsupported features are parsed and reported, never run (language.md section 10). Queries
    -- are supported when the library declares tools (checkQueries), and queries and mutations both
    -- when an interactive host runs them (OpenUI.mount).
    local unsupported = result.unsupported
    local hostTools = input.hostTools and true or false
    local queriesSupported = hostTools or type(lib.tools) == "table"
    for i = 1, #order do
        local stmt = stmts[order[i]]
        if stmt and ((stmt.kind == "mutation" and not hostTools)
            or (stmt.kind == "query" and not queriesSupported)) then
            unsupported[#unsupported + 1] = {
                feature = stmt.kind,
                statementId = stmt.name,
                message = (stmt.kind == "query" and "Query" or "Mutation")
                    .. " statements are parsed but never run by this client; references read the defaults",
            }
        end
    end

    -- State defaults (language.md section 5.1), in source order.
    local state = ctx.state
    local userState = input.userState
    local declared = {}
    for i = 1, #order do
        local stmt = stmts[order[i]]
        if stmt and stmt.kind == "state" then declared[#declared + 1] = stmt end
    end
    sort(declared, function(a, b) return a.seq < b.seq end)
    local stateNames = an.stateNames
    for i = 1, #declared do stateNames[declared[i].name] = nil end
    for i = 1, #declared do
        local stmt = declared[i]
        local name = stmt.name
        local value = NULL
        if userState and userState[name] ~= nil then
            value = userState[name]
        else
            ctx.quiet = 1
            ctx.defaultsMode = 1
            ctx.defaultTainted = false
            ctx.stmt = stmt
            ctx.onStack[name] = true
            local v = eval(ctx, stmt.ast, name, false)
            ctx.onStack[name] = nil
            ctx.stmt = nil
            if ctx.defaultTainted or v == nil or v == DROPPED or isNode(v) then v = NULL end
            ctx.quiet = 0
            ctx.defaultsMode = 0
            value = v
        end
        state[name] = value
    end
    for name in pairs(stateNames) do
        if state[name] == nil then
            local value = userState and userState[name]
            if value == nil then value = NULL end
            state[name] = value
        end
    end
    if userState then
        -- Parsing again never deletes a key.
        for name, value in pairs(userState) do
            if state[name] == nil then state[name] = value end
        end
    end
    result.state = state
    -- Unresolved names seen while computing defaults do not count; evaluation adds its own.
    ctx.unresolved = {}
    for name in pairs(an.unresolved) do ctx.unresolved[name] = true end
    ctx.unstable = 0
    ctx.steps = 0
    ctx.nodeCount = 0

    -- Evaluate the entry.
    local root = nil
    if entryName then
        local v = EVAL.ref(ctx, { k = "ref", name = entryName, p = stmts[entryName].ast.p }, entryName)
        if isNode(v) then root = v end
    end

    if final then
        if not root then
            local entry = entryName and stmts[entryName] or nil
            if not entry and #order == 0 and input.hasText then
                result.errors[#result.errors + 1] = {
                    source = "parser",
                    code = "parse-failed",
                    message = "the response has text but no statement of the form name = expression",
                    hint = "Start with: root = " .. tostring(lib.root or "Component") .. "(...)",
                }
            else
                local dynamic = entry and entry.name == "root" and DYNAMIC[entry.ast.k]
                local line = entry and entry.line or nil
                result.errors[#result.errors + 1] = {
                    source = dynamic and "runtime" or "parser",
                    code = "no-root",
                    statementId = entry and entry.name or nil,
                    message = entry and ('"' .. entry.name .. '" does not evaluate to a component')
                        or "no root statement and no statement calls the library root component",
                    hint = "Define the entry as: root = " .. tostring(lib.root or "Component") .. "(...)",
                    line = line,
                    col = line and 1 or nil,
                }
            end
            result.fatal = true
        elseif fallback then
            local entry = stmts[entryName]
            result.errors[#result.errors + 1] = {
                source = "parser",
                code = "no-root",
                statementId = entryName,
                severity = "warning",
                message = 'no "root" statement; rendering "' .. entryName .. '" because it calls '
                    .. tostring(lib.root),
                hint = 'Name the entry statement "root"',
                line = entry.line,
                col = entry.line and 1 or nil,
            }
        end
    end

    if type(lib.tools) == "table" then checkQueries(ctx, stmts, order, result) end
    if hostTools then listHostTools(ctx, stmts, order, result, type(lib.tools) ~= "table") end

    result.root = root
    result.nodeCount = root and countNodes(root, 0) or 0
    local unresolved = result.unresolved
    for name in pairs(ctx.unresolved) do unresolved[#unresolved + 1] = name end
    sort(unresolved)
    return result
end

Eval.isLiteral = isLiteral
