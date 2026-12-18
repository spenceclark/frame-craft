-- FrameCraft renderer core: shared by the WoW addon and the Studio preview.
-- Pure Lua (5.1 / 5.3 / 5.4). No game globals, no UI calls except through a toolkit.
local _, ns = ...

local FC = ns.FrameCraft or {}
ns.FrameCraft = FC

FC.VERSION = "0.1.0"

local Util = {}
FC.Util = Util

-- Whole number as text, with thousands separators. Safe on every Lua version.
function Util.int(n)
    if type(n) ~= "number" or n ~= n then return "?" end
    local negative = n < 0
    if negative then n = -n end
    local digits = string.format("%d", math.floor(n + 0.5))
    local out = digits
    if #digits > 3 then
        local parts, count = {}, 0
        local first = #digits % 3
        if first > 0 then
            count = count + 1
            parts[count] = string.sub(digits, 1, first)
        end
        for i = first + 1, #digits, 3 do
            count = count + 1
            parts[count] = string.sub(digits, i, i + 2)
        end
        out = table.concat(parts, ",")
    end
    if negative then return "-" .. out end
    return out
end

-- Copper amount as "12g 34s 56c". nil (unknown) stays unknown.
function Util.money(copper)
    if type(copper) ~= "number" or copper ~= copper or copper < 0 then return nil end
    copper = math.floor(copper)
    local gold = math.floor(copper / 10000)
    local silver = math.floor((copper - gold * 10000) / 100)
    local rest = copper - gold * 10000 - silver * 100
    if gold > 0 then
        return Util.int(gold) .. "g " .. Util.int(silver) .. "s " .. Util.int(rest) .. "c"
    elseif silver > 0 then
        return Util.int(silver) .. "s " .. Util.int(rest) .. "c"
    end
    return Util.int(rest) .. "c"
end

function Util.clamp(value, low, high)
    if value < low then return low end
    if value > high then return high end
    return value
end

-- A child slot can hold components, explicit nulls or stray data. Keep components only.
function Util.isNode(value)
    return type(value) == "table" and type(value.type) == "string" and type(value.path) == "string"
end

-- Text key for a data-source argument. Never tostring(): Lua 5.3+ prints 3858.0 for a float.
function Util.key(arg)
    local kind = type(arg)
    if kind == "number" then
        if arg == math.floor(arg) and arg > -1e15 and arg < 1e15 then
            return string.format("%d", math.floor(arg))
        end
        return string.format("%.14g", arg)
    elseif kind == "string" then
        return "s:" .. arg
    elseif kind == "boolean" then
        return arg and "true" or "false"
    end
    return ""
end

-- The single rule for "this result may be saved and deployed". Studio's Deploy button and the
-- server-side validator both call this, so they cannot disagree.
-- Returns true, or false plus a short reason code.
function FC.isDeployable(result)
    if type(result) ~= "table" then return false, "no-result" end
    if result.finished ~= true then return false, "not-finished" end
    if result.incomplete == true then return false, "incomplete" end
    if result.fatal == true or result.root == nil then return false, "no-root" end
    local errors = result.errors
    if type(errors) == "table" then
        for i = 1, #errors do
            if type(errors[i]) ~= "table" or errors[i].severity ~= "warning" then
                return false, "errors"
            end
        end
    end
    if type(result.unresolved) == "table" and #result.unresolved > 0 then
        return false, "unresolved"
    end
    return true
end

-- The library's custom functions (library-spec.json schema.functions), for every host: the game,
-- the Studio preview and the server-side validator. Arguments arrive by name, already checked
-- against the declared params.
local Functions = {}
FC.Functions = Functions

-- @Money(copper): "74g 87s 34c". Negative amounts keep their sign.
function Functions.Money(args)
    local copper = args.copper
    if type(copper) ~= "number" or copper ~= copper then return "?" end
    if copper < 0 then return "-" .. Util.money(-copper) end
    return Util.money(copper)
end

-- @Duration(seconds): "2h 05m", "4m 09s", "45s", "3d 4h".
function Functions.Duration(args)
    local s = args.seconds
    if type(s) ~= "number" or s ~= s or s == math.huge then return "?" end
    if s < 0 then s = 0 end
    s = math.floor(s)
    local days = math.floor(s / 86400)
    local hours = math.floor((s % 86400) / 3600)
    local minutes = math.floor((s % 3600) / 60)
    local seconds = s % 60
    if days > 0 then return Util.int(days) .. "d " .. Util.int(hours) .. "h" end
    if hours > 0 then return Util.int(hours) .. "h " .. string.format("%02d", minutes) .. "m" end
    if minutes > 0 then return Util.int(minutes) .. "m " .. string.format("%02d", seconds) .. "s" end
    return Util.int(seconds) .. "s"
end

-- @Percent(value, maximum): "75%", rounded down so 99.6% never reads 100%. "0%" when maximum is
-- not above 0.
function Functions.Percent(args)
    local value, maximum = args.value, args.maximum
    if type(value) ~= "number" or type(maximum) ~= "number" or maximum <= 0
        or value ~= value or maximum ~= maximum then
        return "0%"
    end
    local p = math.floor(value / maximum * 100)
    if p < 0 then p = 0 end
    return Util.int(p) .. "%"
end
