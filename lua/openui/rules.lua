-- Validation rules for input components (language.md section 5.4), with the small regular
-- expression matcher the `pattern` and `email` rules need. Lua patterns cannot express `{2}`,
-- alternation or groups, so patterns are parsed into an explicit tree and matched by backtracking.
-- Pattern text is data: it is never turned into Lua code or a Lua pattern.
local _, ns = ...
local OpenUI = ns.OpenUI
local Values = OpenUI.Values

local NULL = OpenUI.null
local isArray = OpenUI.isArray
local decodeUtf8, toNumber, toText = Values.decodeUtf8, Values.toNumber, Values.toText
local find = string.find

local Regex = {}
OpenUI.Regex = Regex

local MAX_STEPS = 200000
local MAX_INPUT = 2000
local MAX_PATTERN = 1000
local MAX_REPEAT = 1000

-- ---------------------------------------------------------------------------------------------
-- Pattern parser. Works on code points.

local function isDigit(c) return c >= 48 and c <= 57 end
local function isWord(c)
    return (c >= 48 and c <= 57) or (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or c == 95
end
local function isSpace(c)
    return c == 32 or (c >= 9 and c <= 13) or c == 160 or c == 5760 or (c >= 8192 and c <= 8202)
        or c == 8232 or c == 8233 or c == 8239 or c == 8287 or c == 12288 or c == 65279
end

local CLASS_ESCAPES = {
    [100] = { test = isDigit },                      -- \d
    [68] = { test = isDigit, negate = true },        -- \D
    [119] = { test = isWord },                       -- \w
    [87] = { test = isWord, negate = true },         -- \W
    [115] = { test = isSpace },                      -- \s
    [83] = { test = isSpace, negate = true },        -- \S
}
local CONTROL_ESCAPES = { [110] = 10, [116] = 9, [114] = 13, [102] = 12, [118] = 11, [48] = 0 }

local function hexValue(p, from, count)
    local value = 0
    for i = from, from + count - 1 do
        local c = p[i]
        if not c then return nil end
        local digit
        if c >= 48 and c <= 57 then
            digit = c - 48
        elseif c >= 97 and c <= 102 then
            digit = c - 87
        elseif c >= 65 and c <= 70 then
            digit = c - 55
        else
            return nil
        end
        value = value * 16 + digit
    end
    return value
end

-- Returns the AST, or nil plus a reason for patterns outside the supported subset.
local function compile(pattern)
    local p, n = decodeUtf8(pattern)
    if n > MAX_PATTERN then return nil, "pattern too long" end
    local pos = 1
    local depth = 0
    local parseAlt

    -- Reads an escape after the backslash. Returns a node.
    local function parseEscape(inClass)
        local c = p[pos]
        if not c then return nil, "dangling backslash" end
        pos = pos + 1
        local class = CLASS_ESCAPES[c]
        if class then return { t = "set", test = class.test, negate = class.negate } end
        if not inClass then
            if c == 98 then return { t = "wordb", negate = false } end
            if c == 66 then return { t = "wordb", negate = true } end
            if c >= 49 and c <= 57 then return nil, "backreferences are not supported" end
            if c == 107 then return nil, "named backreferences are not supported" end
        elseif c == 98 then
            return { t = "char", cp = 8 }
        end
        local control = CONTROL_ESCAPES[c]
        if control then return { t = "char", cp = control } end
        if c == 120 then
            local value = hexValue(p, pos, 2)
            if value then
                pos = pos + 2
                return { t = "char", cp = value }
            end
        elseif c == 117 then
            local value = hexValue(p, pos, 4)
            if value then
                pos = pos + 4
                return { t = "char", cp = value }
            end
        end
        return { t = "char", cp = c }
    end

    local function parseClass()
        local node = { t = "class", negate = false, items = {} }
        if p[pos] == 94 then
            node.negate = true
            pos = pos + 1
        end
        local first = true
        while true do
            local c = p[pos]
            if not c then return nil, "unterminated character class" end
            if c == 93 and not first then
                pos = pos + 1
                break
            end
            first = false
            local item
            if c == 92 then
                pos = pos + 1
                local escaped, reason = parseEscape(true)
                if not escaped then return nil, reason end
                item = escaped
            else
                pos = pos + 1
                item = { t = "char", cp = c }
            end
            if item.t == "char" and p[pos] == 45 and p[pos + 1] and p[pos + 1] ~= 93 then
                pos = pos + 1
                local hi = p[pos]
                pos = pos + 1
                if hi == 92 then
                    local escaped, reason = parseEscape(true)
                    if not escaped then return nil, reason end
                    if escaped.t ~= "char" then return nil, "invalid range in character class" end
                    hi = escaped.cp
                end
                if hi < item.cp then return nil, "range out of order in character class" end
                node.items[#node.items + 1] = { lo = item.cp, hi = hi }
            elseif item.t == "char" then
                node.items[#node.items + 1] = { lo = item.cp, hi = item.cp }
            else
                node.items[#node.items + 1] = item
            end
        end
        return node
    end

    local function parseAtom()
        local c = p[pos]
        if c == 40 then
            pos = pos + 1
            local look = nil
            if p[pos] == 63 then
                local kind = p[pos + 1]
                if kind == 58 then
                    pos = pos + 2
                elseif kind == 61 or kind == 33 then
                    look = { t = "look", negate = kind == 33 }
                    pos = pos + 2
                else
                    return nil, "this group syntax is not supported"
                end
            end
            depth = depth + 1
            if depth > 50 then return nil, "pattern nested too deeply" end
            local inner, reason = parseAlt()
            depth = depth - 1
            if not inner then return nil, reason end
            if p[pos] ~= 41 then return nil, "unterminated group" end
            pos = pos + 1
            if look then
                look.node = inner
                return look
            end
            return inner
        elseif c == 91 then
            pos = pos + 1
            return parseClass()
        elseif c == 46 then
            pos = pos + 1
            return { t = "any" }
        elseif c == 94 then
            pos = pos + 1
            return { t = "bol" }
        elseif c == 36 then
            pos = pos + 1
            return { t = "eol" }
        elseif c == 92 then
            pos = pos + 1
            return parseEscape(false)
        elseif c == 42 or c == 43 or c == 63 then
            return nil, "nothing to repeat"
        end
        pos = pos + 1
        return { t = "char", cp = c }
    end

    -- {n}, {n,} or {n,m} at pos (after the brace). Returns min, max, next offset.
    local function parseBraces(from)
        local i = from
        local min = nil
        while p[i] and isDigit(p[i]) do
            min = (min or 0) * 10 + (p[i] - 48)
            if min > MAX_REPEAT then return nil end
            i = i + 1
        end
        if not min then return nil end
        local max = min
        if p[i] == 44 then
            i = i + 1
            max = nil
            while p[i] and isDigit(p[i]) do
                max = (max or 0) * 10 + (p[i] - 48)
                if max > MAX_REPEAT then return nil end
                i = i + 1
            end
            if not max then max = math.huge end
        end
        if p[i] ~= 125 then return nil end
        if max < min then return nil end
        return min, max, i + 1
    end

    local function parseQuantified()
        local atom, reason = parseAtom()
        if not atom then return nil, reason end
        while true do
            local c = p[pos]
            local min, max
            if c == 42 then
                min, max = 0, math.huge
                pos = pos + 1
            elseif c == 43 then
                min, max = 1, math.huge
                pos = pos + 1
            elseif c == 63 then
                min, max = 0, 1
                pos = pos + 1
            elseif c == 123 then
                local lo, hi, nextPos = parseBraces(pos + 1)
                if not lo then break end
                min, max = lo, hi
                pos = nextPos
            else
                break
            end
            local lazy = false
            if p[pos] == 63 then
                lazy = true
                pos = pos + 1
            end
            if atom.t == "bol" or atom.t == "eol" or atom.t == "wordb" or atom.t == "look" then
                -- A repeated assertion matches like a single one (or not at all when min is 0).
                if min == 0 then atom = { t = "seq", items = {} } end
            else
                atom = { t = "rep", node = atom, min = min, max = max, lazy = lazy }
            end
        end
        return atom
    end

    local function parseSeq()
        local items = {}
        while true do
            local c = p[pos]
            if not c or c == 124 or c == 41 then break end
            local item, reason = parseQuantified()
            if not item then return nil, reason end
            items[#items + 1] = item
        end
        if #items == 1 then return items[1] end
        return { t = "seq", items = items }
    end

    parseAlt = function()
        local first, reason = parseSeq()
        if not first then return nil, reason end
        if p[pos] ~= 124 then return first end
        local branches = { first }
        while p[pos] == 124 do
            pos = pos + 1
            local branch, why = parseSeq()
            if not branch then return nil, why end
            branches[#branches + 1] = branch
        end
        return { t = "alt", branches = branches }
    end

    local ast, reason = parseAlt()
    if not ast then return nil, reason end
    if pos <= n then return nil, "unmatched )" end
    return ast
end

-- ---------------------------------------------------------------------------------------------
-- Backtracking matcher

local function classMatches(node, c)
    local items = node.items
    local hit = false
    for i = 1, #items do
        local item = items[i]
        if item.test then
            local ok = item.test(c)
            if item.negate then ok = not ok end
            if ok then
                hit = true
                break
            end
        elseif c >= item.lo and c <= item.hi then
            hit = true
            break
        end
    end
    if node.negate then return not hit end
    return hit
end

local function accept() return true end

local function search(ast, input, n)
    local steps = 0
    local match

    local function sequence(items, index, i, k)
        if index > #items then return k(i) end
        return match(items[index], i, function(j) return sequence(items, index + 1, j, k) end)
    end

    local function repeatNode(node, i, count, k)
        local inner, min, max = node.node, node.min, node.max
        if node.lazy then
            if count >= min and k(i) then return true end
            if count < max then
                return match(inner, i, function(j)
                    if j == i then return false end
                    return repeatNode(node, j, count + 1, k)
                end)
            end
            return false
        end
        if count < max then
            local ok = match(inner, i, function(j)
                -- An empty iteration cannot make progress: stop repeating here.
                if j == i then return k(j) end
                return repeatNode(node, j, count + 1, k)
            end)
            if ok then return true end
        end
        if count >= min then return k(i) end
        return false
    end

    match = function(node, i, k)
        steps = steps + 1
        if steps > MAX_STEPS then error("regex budget", 0) end
        local t = node.t
        if t == "char" then
            return input[i] == node.cp and k(i + 1)
        elseif t == "any" then
            local c = input[i]
            return c ~= nil and c ~= 10 and c ~= 13 and c ~= 8232 and c ~= 8233 and k(i + 1)
        elseif t == "class" then
            local c = input[i]
            return c ~= nil and classMatches(node, c) and k(i + 1)
        elseif t == "set" then
            local c = input[i]
            if c == nil then return false end
            local ok = node.test(c)
            if node.negate then ok = not ok end
            return ok and k(i + 1)
        elseif t == "seq" then
            return sequence(node.items, 1, i, k)
        elseif t == "alt" then
            local branches = node.branches
            for b = 1, #branches do
                if match(branches[b], i, k) then return true end
            end
            return false
        elseif t == "rep" then
            return repeatNode(node, i, 0, k)
        elseif t == "bol" then
            return i == 1 and k(i)
        elseif t == "eol" then
            return i == n + 1 and k(i)
        elseif t == "wordb" then
            local before = i > 1 and isWord(input[i - 1])
            local after = i <= n and isWord(input[i])
            local boundary = before ~= after
            if node.negate then boundary = not boundary end
            return boundary and k(i)
        elseif t == "look" then
            local ok = match(node.node, i, accept) and true or false
            if ok == node.negate then return false end
            return k(i)
        end
        return false
    end

    for start = 1, n + 1 do
        if match(ast, start, accept) then return true end
    end
    return false
end

-- Regex.test(pattern, text): true or false, or nil plus a reason when the pattern is outside
-- the supported subset or the match ran out of budget.
function Regex.test(pattern, text)
    if type(pattern) ~= "string" or type(text) ~= "string" then return nil, "not a string" end
    local ast, reason = compile(pattern)
    if not ast then return nil, reason end
    local input, n = decodeUtf8(text)
    if n > MAX_INPUT then return nil, "text too long" end
    local ok, result = pcall(search, ast, input, n)
    if not ok then return nil, tostring(result) end
    return result and true or false
end

-- ---------------------------------------------------------------------------------------------
-- Rules

local EMAIL = "^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$"
local RULE_ORDER = { "required", "email", "url", "numeric", "minLength", "maxLength", "min", "max", "pattern" }

local function isEmpty(v)
    if v == nil or v == NULL or v == "" then return true end
    if type(v) == "table" then
        if isArray(v) then return #v == 0 end
        if getmetatable(v) == nil then return next(v) == nil end
    end
    return false
end

local function lengthOf(v)
    if type(v) == "string" then
        local _, n = decodeUtf8(v)
        return n
    end
    if isArray(v) then return #v end
    local _, n = decodeUtf8(toText(v))
    return n
end

local CHECKS = {}

function CHECKS.email(v)
    return Regex.test(EMAIL, toText(v)) == true
end

function CHECKS.url(v)
    -- An absolute URL with a scheme and a host.
    local s = toText(v)
    if find(s, "%s") then return false end
    return find(s, "^[A-Za-z][A-Za-z0-9+.-]*://[^/?#]+") ~= nil
end

function CHECKS.numeric(v)
    if type(v) == "number" then return v == v end
    if type(v) ~= "string" or not find(v, "%S") then return false end
    -- ECMAScript parseFloat reads the longest numeric prefix.
    return find(v, "^%s*[+-]?[0-9]") ~= nil or find(v, "^%s*[+-]?%.[0-9]") ~= nil
        or find(v, "^%s*[+-]?Infinity") ~= nil
end

function CHECKS.minLength(v, limit) return lengthOf(v) >= toNumber(limit) end
function CHECKS.maxLength(v, limit) return lengthOf(v) <= toNumber(limit) end
function CHECKS.min(v, limit) return toNumber(v) >= toNumber(limit) end
function CHECKS.max(v, limit) return toNumber(v) <= toNumber(limit) end

function CHECKS.pattern(v, pattern)
    if type(pattern) ~= "string" then return true end
    local ok = Regex.test(pattern, toText(v))
    -- A pattern this matcher cannot run does not block the field.
    if ok == nil then return true end
    return ok
end

-- OpenUI.validateRules(rules, value) -> valid, failedRule
-- `rules` is the rules object of an input component, for example { required = true, email = true }.
-- Every rule except `required` skips empty values; the first failing rule is returned.
function OpenUI.validateRules(rules, value)
    if type(rules) ~= "table" or rules == NULL then return true, nil end
    local empty = isEmpty(value)
    for i = 1, #RULE_ORDER do
        local name = RULE_ORDER[i]
        local setting = rules[name]
        if setting ~= nil and setting ~= NULL and setting ~= false then
            if name == "required" then
                if empty then return false, name end
            elseif not empty and not CHECKS[name](value, setting) then
                return false, name
            end
        end
    end
    return true, nil
end
