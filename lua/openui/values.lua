-- Value model and coercion (language.md section 3.1 and 3.2).
--
-- Lua representation of OpenUI values:
--   string, number, boolean      plain Lua values
--   null                         OpenUI.null
--   array                        table marked with OpenUI.array (1-based, no holes)
--   object                       plain table with string keys
--   component instance           table tagged with the node metatable: { type, props, statementId, path }
--   action                       table tagged with the action metatable: { actions = { { action, args } } }
--   binding                      table tagged with the binding metatable: { ["$binding"] = "$name", value = v }
local _, ns = ...
local OpenUI = ns.OpenUI

local Values = {}
OpenUI.Values = Values

local NULL = OpenUI.null
local isArray = OpenUI.isArray
local formatNumber = OpenUI.util.formatNumber
local find, sub, byte = string.find, string.sub, string.byte
local floor = math.floor
local HUGE = math.huge

local NODE_MT = OpenUI._nodeMT or { __openuiNode = true }
local ACTION_MT = OpenUI._actionMT or { __openuiAction = true }
local BINDING_MT = OpenUI._bindingMT or { __openuiBinding = true }
OpenUI._nodeMT, OpenUI._actionMT, OpenUI._bindingMT = NODE_MT, ACTION_MT, BINDING_MT
Values.NODE_MT, Values.ACTION_MT, Values.BINDING_MT = NODE_MT, ACTION_MT, BINDING_MT

local function isNode(v) return type(v) == "table" and getmetatable(v) == NODE_MT end
local function isAction(v) return type(v) == "table" and getmetatable(v) == ACTION_MT end
local function isBinding(v) return type(v) == "table" and getmetatable(v) == BINDING_MT end
local function isObject(v)
    return type(v) == "table" and v ~= NULL and getmetatable(v) == nil
end

OpenUI.isNode, OpenUI.isAction, OpenUI.isBinding, OpenUI.isObject = isNode, isAction, isBinding, isObject
Values.isNode, Values.isAction, Values.isBinding, Values.isObject = isNode, isAction, isBinding, isObject

-- "string" | "number" | "boolean" | "null" | "array" | "object" | "component" | "action" | "binding"
local function typeOf(v)
    local t = type(v)
    if t ~= "table" then
        if v == nil then return "null" end
        return t
    end
    if v == NULL then return "null" end
    local mt = getmetatable(v)
    if mt == nil then return "object" end
    if mt == NODE_MT then return "component" end
    if mt == ACTION_MT then return "action" end
    if mt == BINDING_MT then return "binding" end
    if isArray(v) then return "array" end
    return "object"
end
Values.typeOf = typeOf

-- ECMA-262 StringToNumber. Returns nil for NaN.
local function stringToNumber(s)
    s = string.match(s, "^%s*(.-)%s*$")
    if s == "" then return 0 end
    if find(s, "^[+-]?[0-9]+%.?[0-9]*$") or find(s, "^[+-]?%.[0-9]+$")
        or find(s, "^[+-]?[0-9]+%.?[0-9]*[eE][+-]?[0-9]+$") or find(s, "^[+-]?%.[0-9]+[eE][+-]?[0-9]+$") then
        local n = tonumber(s)
        if n == nil and byte(s, 1) == 43 then n = tonumber(sub(s, 2)) end
        if n then return n + 0.0 end
        return nil
    end
    if find(s, "^0[xX][0-9a-fA-F]+$") then
        local n = tonumber(sub(s, 3), 16)
        if n then return n + 0.0 end
        return nil
    end
    if s == "Infinity" or s == "+Infinity" then return HUGE end
    if s == "-Infinity" then return -HUGE end
    return nil
end
Values.stringToNumber = stringToNumber

-- toNumber of section 3.1: a string that does not parse is 0, NaN never appears.
local function toNumber(v)
    local t = type(v)
    if t == "number" then
        if v ~= v then return 0 end
        return v
    elseif t == "string" then
        return stringToNumber(v) or 0
    elseif t == "boolean" then
        return v and 1 or 0
    end
    return 0
end
Values.toNumber = toNumber

local function truthy(v)
    local t = type(v)
    if t == "boolean" then return v end
    if t == "number" then return v ~= 0 and v == v end
    if t == "string" then return v ~= "" end
    if v == nil or v == NULL then return false end
    return true
end
Values.truthy = truthy

local MAX_LIST_TEXT = 262144

-- ECMA-262 ToString for the value model.
local toText
toText = function(v, depth)
    local t = type(v)
    if t == "string" then return v end
    if t == "number" then return formatNumber(v) end
    if t == "boolean" then return v and "true" or "false" end
    if v == nil or v == NULL then return "null" end
    if isArray(v) then
        depth = depth or 0
        if depth > 16 then return "" end
        local parts = {}
        local total = 0
        for i = 1, #v do
            local item = v[i]
            if item == NULL or item == nil then
                parts[i] = ""
            else
                parts[i] = toText(item, depth + 1)
            end
            total = total + #parts[i] + 1
            -- Bounded: text built from a list never grows without limit.
            if total > MAX_LIST_TEXT then break end
        end
        return table.concat(parts, ",")
    end
    return "[object Object]"
end
Values.toText = toText

-- Operand of a string join: null becomes "".
local function joinText(v)
    if v == nil or v == NULL then return "" end
    return toText(v)
end
Values.joinText = joinText

-- ECMA-262 IsLooselyEqual.
local function looseEquals(a, b)
    if a == nil then a = NULL end
    if b == nil then b = NULL end
    if a == NULL or b == NULL then return a == b end
    local ta, tb = type(a), type(b)
    if ta == tb then
        if ta == "table" then return rawequal(a, b) end
        return a == b
    end
    if ta == "boolean" then return looseEquals(a and 1 or 0, b) end
    if tb == "boolean" then return looseEquals(a, b and 1 or 0) end
    if ta == "number" and tb == "string" then
        local n = stringToNumber(b)
        return n ~= nil and n == a
    end
    if ta == "string" and tb == "number" then
        local n = stringToNumber(a)
        return n ~= nil and n == b
    end
    if ta == "table" then return looseEquals(toText(a), b) end
    if tb == "table" then return looseEquals(a, toText(b)) end
    return false
end
Values.looseEquals = looseEquals

-- ---------------------------------------------------------------------------------------------
-- Collation: an approximation of ECMAScript localeCompare with no arguments (root collation).
-- Primary strength folds case and accents, secondary compares accents, tertiary puts lower case
-- first. Covers ASCII, Latin-1 Supplement and Latin Extended-A; other code points sort after
-- letters by code point.

local LATIN1 = "AAAAAAACEEEEIIIIDNOOOOO.OUUUUYTsaaaaaaaceeeeiiiidnooooo.ouuuuyty"
local LATIN_A = "AaAaAaCcCcCcCcDdDdEeEeEeEeEeGgGgGgGgHhHhIiIiIiIiIiIiJjKkkLlLlLlLlLl"
    .. "NnNnNnnNnOoOoOoOoRrRrRrSsSsSsSsTtTtTtUuUuUuUuUuUuWwYyYZzZzZzs"

local function decodeUtf8(s)
    local out, n = {}, 0
    local i, len = 1, #s
    while i <= len do
        local c = byte(s, i)
        local cp, size = c, 1
        if c >= 240 then
            local b2, b3, b4 = byte(s, i + 1, i + 3)
            if b2 and b3 and b4 then
                cp = (c - 240) * 262144 + (b2 - 128) * 4096 + (b3 - 128) * 64 + (b4 - 128)
                size = 4
            end
        elseif c >= 224 then
            local b2, b3 = byte(s, i + 1, i + 2)
            if b2 and b3 then
                cp = (c - 224) * 4096 + (b2 - 128) * 64 + (b3 - 128)
                size = 3
            end
        elseif c >= 192 then
            local b2 = byte(s, i + 1)
            if b2 then
                cp = (c - 192) * 64 + (b2 - 128)
                size = 2
            end
        end
        n = n + 1
        out[n] = cp
        i = i + size
    end
    return out, n
end
Values.decodeUtf8 = decodeUtf8

-- Returns primary (nil = ignorable), secondary, tertiary weights of a code point.
local function weights(cp)
    if cp >= 97 and cp <= 122 then return 3000 + cp, 0, 0 end
    if cp >= 65 and cp <= 90 then return 3000 + cp + 32, 0, 1 end
    if cp >= 48 and cp <= 57 then return 2000 + cp, 0, 0 end
    if cp < 128 then
        if cp == 32 or (cp >= 9 and cp <= 13) then return 100 + cp, 0, 0 end
        return 1000 + cp, 0, 0
    end
    if cp >= 192 and cp <= 255 then
        local base = byte(LATIN1, cp - 191)
        if base ~= 46 then
            local upper = base >= 65 and base <= 90
            local lowerCp = (cp <= 222) and (cp + 32) or cp
            return 3000 + (upper and base + 32 or base), lowerCp, upper and 1 or 0
        end
        return 1000 + cp, 0, 0
    end
    if cp >= 256 and cp <= 383 then
        local base = byte(LATIN_A, cp - 255)
        local upper = base >= 65 and base <= 90
        return 3000 + (upper and base + 32 or base), upper and cp + 1 or cp, upper and 1 or 0
    end
    if cp >= 768 and cp <= 879 then return nil, cp, 0 end
    if cp >= 160 and cp < 192 then return 1000 + cp, 0, 0 end
    return 10000 + cp, 0, 0
end

local function collationKey(s)
    local cps, n = decodeUtf8(s)
    local p, np = {}, 0
    local sec, ter = {}, {}
    for i = 1, n do
        local w1, w2, w3 = weights(cps[i])
        if w1 then
            np = np + 1
            p[np] = w1
            sec[np] = w2
            ter[np] = w3
        elseif np > 0 then
            sec[np] = sec[np] * 1000 + w2
        end
    end
    return p, sec, ter, np
end

local function compareLists(a, b, na, nb)
    local n = na < nb and na or nb
    for i = 1, n do
        local x, y = a[i], b[i]
        if x ~= y then return x < y and -1 or 1 end
    end
    if na == nb then return 0 end
    return na < nb and -1 or 1
end

-- Returns -1, 0 or 1.
function Values.localeCompare(a, b)
    if a == b then return 0 end
    local pa, sa, ta, na = collationKey(a)
    local pb, sb, tb, nb = collationKey(b)
    local c = compareLists(pa, pb, na, nb)
    if c ~= 0 then return c end
    c = compareLists(sa, sb, na, nb)
    if c ~= 0 then return c end
    c = compareLists(ta, tb, na, nb)
    if c ~= 0 then return c end
    return a < b and -1 or 1
end

-- JavaScript Math.round: a half rounds up (toward +infinity).
function Values.round(x, decimals)
    local m = 1
    if decimals and decimals ~= 0 then m = 10 ^ floor(decimals) end
    local r = floor(x * m + 0.5) / m
    if r ~= r or r == HUGE or r == -HUGE then return x end
    return r
end

-- Host data (a query result) to OpenUI values. Plain Lua in: nil, booleans, finite numbers,
-- strings and tables. A table whose keys are exactly 1..n is an array (an empty table too);
-- any other table is an object with its string keys. Functions, userdata, non-finite numbers
-- and tables nested deeper than 12 levels become null. The input is never modified.
local function fromLua(v, depth)
    local t = type(v)
    if v == nil or v == NULL then return NULL end
    if t == "boolean" or t == "string" then return v end
    if t == "number" then
        if v ~= v or v == HUGE or v == -HUGE then return NULL end
        return v
    end
    if t ~= "table" or depth > 12 then return NULL end
    if getmetatable(v) ~= nil and not isArray(v) then return NULL end
    local n, count = #v, 0
    for _ in pairs(v) do count = count + 1 end
    if count == n then
        local out = {}
        for i = 1, n do out[i] = fromLua(v[i], depth + 1) end
        return OpenUI.array(out)
    end
    local out = {}
    for key, value in pairs(v) do
        if type(key) == "string" then out[key] = fromLua(value, depth + 1) end
    end
    return out
end

function OpenUI.fromLua(v)
    return fromLua(v, 0)
end
