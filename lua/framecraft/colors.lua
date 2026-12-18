-- Colour names and hex strings to { r, g, b, a } in 0..1. Also the "color" string format
-- validator for the library (docs/contracts.md section 3).
local _, ns = ...
local FC = ns.FrameCraft

local Colors = {}
FC.Colors = Colors

local NAMED = {
    white = { 1, 1, 1 },
    gray = { 0.62, 0.62, 0.62 },
    grey = { 0.62, 0.62, 0.62 },
    black = { 0, 0, 0 },
    gold = { 1, 0.82, 0 },
    yellow = { 1, 1, 0.2 },
    orange = { 1, 0.5, 0.1 },
    red = { 0.9, 0.2, 0.2 },
    green = { 0.2, 0.8, 0.3 },
    blue = { 0.25, 0.55, 1 },
    purple = { 0.64, 0.21, 0.93 },
}
Colors.NAMED = NAMED

local function hexByte(text, first, width)
    local part = string.sub(text, first, first + width - 1)
    if width == 1 then part = part .. part end
    return tonumber(part, 16) / 255
end

-- Returns r, g, b, a or nil when the text is not a colour.
function Colors.parse(text)
    if type(text) ~= "string" then return nil end
    local named = NAMED[string.lower(text)]
    if named then return named[1], named[2], named[3], 1 end
    local hex = string.match(text, "^#(%x+)$")
    if not hex then return nil end
    local n = #hex
    if n == 3 then
        return hexByte(hex, 1, 1), hexByte(hex, 2, 1), hexByte(hex, 3, 1), 1
    elseif n == 6 then
        return hexByte(hex, 1, 2), hexByte(hex, 3, 2), hexByte(hex, 5, 2), 1
    elseif n == 8 then
        return hexByte(hex, 1, 2), hexByte(hex, 3, 2), hexByte(hex, 5, 2), hexByte(hex, 7, 2)
    end
    return nil
end

function Colors.isValid(text)
    return Colors.parse(text) ~= nil
end

-- Colour table for a toolkit ({ r, g, b, a }), or the fallback when text is nil or invalid.
function Colors.resolve(text, fallback)
    local r, g, b, a = Colors.parse(text)
    if not r then return fallback end
    return { r = r, g = g, b = b, a = a }
end

function Colors.rgb(r, g, b, a)
    return { r = r, g = g, b = b, a = a or 1 }
end

if ns.FrameCraftLibrary then
    ns.FrameCraftLibrary.formats = ns.FrameCraftLibrary.formats or {}
    ns.FrameCraftLibrary.formats.color = Colors.isValid
end
