-- FrameCraft addon bootstrap: shared helpers for the native (WoW only) half of the addon.
-- First file of addon/FrameCraft/files.txt. Everything the addon adds lives under
-- ns.FrameCraft.Addon so it cannot collide with the shared renderer in ns.FrameCraft.
local addonName, ns = ...

local FC = ns.FrameCraft or {}
ns.FrameCraft = FC

local Addon = FC.Addon or {}
FC.Addon = Addon

Addon.name = type(addonName) == "string" and addonName or "FrameCraft"
Addon.VERSION = "0.1.0"            -- kept equal to framecraft.config.ADDON_VERSION by a test
Addon.SCHEMA_VERSION = 1           -- Generated.lua and FrameCraftDB schema
Addon.DIAGNOSTIC_PANEL_ID = "framecraft:diagnostic"

Addon.limits = {
    maxPanels = 20,                -- docs/spec.md section 10
    maxSourceBytes = 65536,
    maxTitleBytes = 320,           -- 80 characters of up to four bytes each
    maxIdBytes = 128,
    maxDiagnostics = 30,
    maxMessageBytes = 200,
}

local floor = math.floor
local HUGE = math.huge

-- Forever returns "secret" values for some game data. A secret may be handed to a widget but
-- comparing it, doing maths on it or converting it to a string throws. Every value read from
-- a game API goes through one of these guards before anything else touches it.
local function isSecret(v)
    local check = issecretvalue
    if check and check(v) then return true end
    return false
end

-- The value itself, or nil when it is secret. nil means "unknown", never 0 or false.
local function plain(v)
    if isSecret(v) then return nil end
    return v
end

-- A finite plain number, else nil.
local function plainNumber(v)
    if isSecret(v) then return nil end
    if type(v) ~= "number" then return nil end
    if v ~= v or v == HUGE or v == -HUGE then return nil end
    return v
end

local function plainString(v)
    if isSecret(v) then return nil end
    if type(v) ~= "string" then return nil end
    return v
end

Addon.isSecret = isSecret
Addon.plain = plain
Addon.plainNumber = plainNumber
Addon.plainString = plainString

-- Whole number as text. Never tostring() a number: Lua 5.3+ prints 3.0.
function Addon.formatInt(n)
    if type(n) ~= "number" or n ~= n or n == HUGE or n == -HUGE then return "?" end
    return string.format("%d", floor(n + 0.5))
end

-- Cut text to at most maxBytes without splitting a UTF-8 sequence.
local function truncate(text, maxBytes)
    if #text <= maxBytes then return text end
    local cut = maxBytes
    while cut > 0 do
        local byte = string.byte(text, cut + 1)
        if byte == nil or byte < 128 or byte >= 192 then break end
        cut = cut - 1
    end
    return string.sub(text, 1, cut)
end
Addon.truncate = truncate

local function controlToSpace(char)
    if char == "\n" then return nil end
    return " "
end

-- Text from Generated.lua or SavedVariables is data. In WoW a "|" starts an escape sequence
-- (colours, textures, hyperlinks), so it is doubled, which the client draws as a literal "|".
-- Control characters other than newline become spaces.
function Addon.displayText(value, maxBytes)
    local text
    if type(value) == "string" then
        text = value
    elseif type(value) == "number" then
        if value == floor(value) and value > -1e15 and value < 1e15 then
            text = string.format("%d", value)
        else
            text = string.format("%.14g", value)
        end
    elseif type(value) == "boolean" then
        text = value and "true" or "false"
    else
        return ""
    end
    if maxBytes then text = truncate(text, maxBytes) end
    text = string.gsub(text, "%c", controlToSpace)
    text = string.gsub(text, "|", "||")
    return text
end

-- Bounded diagnostics. Newest last; the oldest entries are dropped beyond the cap.
Addon.diagnostics = Addon.diagnostics or {}

function Addon.note(kind, message)
    local list = Addon.diagnostics
    local text = truncate(tostring(message), Addon.limits.maxMessageBytes)
    list[#list + 1] = { kind = tostring(kind), message = text }
    while #list > Addon.limits.maxDiagnostics do
        table.remove(list, 1)
    end
    return text
end

function Addon.clearDiagnostics()
    Addon.diagnostics = {}
end

-- A caught Lua error is a bug, not bad data: keep it for /framecraft status and also hand it
-- to the client's error handler so BugSack records it. Never lets the handler's own failure out.
function Addon.reportError(where, err)
    local text = Addon.note("error", tostring(where) .. ": " .. tostring(err))
    local getHandler = geterrorhandler
    if type(getHandler) == "function" then
        pcall(function()
            local handler = getHandler()
            if type(handler) == "function" then handler("FrameCraft " .. text) end
        end)
    end
    return text
end

local PREFIX = "|cff66ccffFrameCraft|r: "

-- One chat line. `message` must already be display-safe (see Addon.displayText).
function Addon.print(message)
    local line = PREFIX .. tostring(message)
    local chat = DEFAULT_CHAT_FRAME
    if chat and chat.AddMessage then
        chat:AddMessage(line)
    elseif print then
        print(line)
    end
end
