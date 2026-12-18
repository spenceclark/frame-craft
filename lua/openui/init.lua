-- OpenUI Lang 1.0 runtime for Lua 5.1 / 5.3 / 5.4 (docs/contracts.md section 4).
-- First file of lua/openui/files.txt: creates ns.OpenUI and the value helpers every other file uses.
local _, ns = ...

local OpenUI = ns.OpenUI or {}
ns.OpenUI = OpenUI

OpenUI.VERSION = "0.1.0"          -- version of this runtime
OpenUI.LANG_VERSION = "1.0"       -- OpenUI Lang fixture suite this runtime targets
OpenUI.SPEC_REVISION = "1.1"      -- language.md document revision

-- Explicit null. Never Lua nil inside arrays or objects.
local NULL = OpenUI.null
if NULL == nil then
    NULL = setmetatable({}, {
        __tostring = function() return "null" end,
        __newindex = function() error("OpenUI.null is read-only", 2) end,
    })
    OpenUI.null = NULL
end

-- Arrays are marked with a shared metatable so an empty array is not an empty object.
local ARRAY_MT = OpenUI._arrayMT or { __openuiArray = true }
OpenUI._arrayMT = ARRAY_MT

function OpenUI.array(t)
    if t == nil then t = {} end
    return setmetatable(t, ARRAY_MT)
end

function OpenUI.isArray(t)
    return type(t) == "table" and getmetatable(t) == ARRAY_MT
end

local util = OpenUI.util or {}
OpenUI.util = util

local HUGE = math.huge
local floor = math.floor

-- Number to string following ECMA-262 Number::toString closely enough for UI text:
-- integers print without ".0" on every Lua version, fractions print the shortest form that
-- reads back as the same double.
function util.formatNumber(n)
    if type(n) ~= "number" then return tostring(n) end
    if n ~= n then return "NaN" end
    if n == HUGE then return "Infinity" end
    if n == -HUGE then return "-Infinity" end
    if n == 0 then return "0" end
    local a = n < 0 and -n or n
    if a < 1e15 and n == floor(n) then
        -- Not "%d": Lua 5.1 formats it through a C int, which wraps above 2^31.
        return string.format("%.0f", n)
    end
    local s
    for precision = 1, 17 do
        s = string.format("%." .. precision .. "g", n)
        if tonumber(s) == n then break end
    end
    local mantissa, exponent = s:match("^(.-)e([+-]?%d+)$")
    if not mantissa then return s end
    -- JavaScript switches to exponent form only for >= 1e21 and < 1e-6.
    local e = tonumber(exponent)
    local sign = ""
    if mantissa:sub(1, 1) == "-" then
        sign = "-"
        mantissa = mantissa:sub(2)
    end
    local intPart, fracPart = mantissa:match("^(%d+)%.?(%d*)$")
    local digits = intPart .. fracPart
    local pointPos = #intPart + e
    if e >= 21 or e < -6 then
        local m = digits:sub(1, 1)
        if #digits > 1 then m = m .. "." .. digits:sub(2) end
        return sign .. m .. "e" .. (e < 0 and "-" or "+") .. string.format("%.0f", e < 0 and -e or e)
    end
    if pointPos <= 0 then
        return sign .. "0." .. string.rep("0", -pointPos) .. digits
    end
    if pointPos >= #digits then
        return sign .. digits .. string.rep("0", pointPos - #digits)
    end
    return sign .. digits:sub(1, pointPos) .. "." .. digits:sub(pointPos + 1)
end
