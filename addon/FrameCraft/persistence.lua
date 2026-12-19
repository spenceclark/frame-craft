-- FrameCraftDB: local per-panel settings, keyed by the stable panel id from Studio.
--
--   FrameCraftDB = {
--       schemaVersion = 1,
--       seq = 12,                              -- load counter, used to age out retired panels
--       panels = { [id] = { point, x, y, locked, hidden, state = {}, seen = 12 } },
--       auraLengths = { ["Seal of Fury"] = 30 },   -- seconds, learned when the game showed them
--   }
--
-- Only the game writes this table. Everything read back from disk is validated: a wrong type
-- resets that field to its default and a corrupted table is replaced by a fresh one.
local _, ns = ...
local Addon = ns.FrameCraft.Addon

local Persistence = {}
Addon.Persistence = Persistence

Persistence.SCHEMA_VERSION = 1
Persistence.MAX_RETIRED = 20       -- settings kept for panels that are no longer deployed
Persistence.MAX_STORED = 64        -- hard cap on entries accepted from disk
Persistence.MAX_STATE_KEYS = 2048     -- entries (tables and leaves) in one panel's state
Persistence.MAX_STATE_DEPTH = 8
Persistence.MAX_STATE_STRING = 1024
Persistence.MAX_ID_BYTES = 128
Persistence.MAX_COORDINATE = 100000

local floor = math.floor
local HUGE = math.huge
local POINTS = { TOPLEFT = true, TOP = true }

local current = nil                -- the validated table, also assigned to the global

local function finite(v)
    return type(v) == "number" and v == v and v ~= HUGE and v ~= -HUGE
end

local function fresh()
    return { schemaVersion = Persistence.SCHEMA_VERSION, seq = 0, panels = {}, auraLengths = {} }
end

Persistence.MAX_AURA_LENGTHS = 200

-- Learned buff lengths: name (at most 80 bytes) -> seconds, 0 to a day.
local function cleanLengths(raw)
    local out, n = {}, 0
    if type(raw) ~= "table" then return out end
    for name, seconds in pairs(raw) do
        if n >= Persistence.MAX_AURA_LENGTHS then break end
        if type(name) == "string" and #name >= 1 and #name <= 80 and finite(seconds)
            and seconds >= 0 and seconds <= 86400 then
            out[name] = seconds
            n = n + 1
        end
    end
    return out
end

local function validId(id)
    return type(id) == "string" and #id >= 1 and #id <= Persistence.MAX_ID_BYTES
end

local function sortKeys(keys)
    table.sort(keys, function(a, b)
        local ta, tb = type(a), type(b)
        if ta ~= tb then return ta < tb end
        return a < b
    end)
end

-- Panel state is plain data owned by the renderer (contracts section 5.3): nested tables with
-- string (or number) keys and boolean, number or string leaves, for example
-- state.components.goals.checked["Check mail"] = true. Nesting is kept exactly as saved;
-- anything else (functions, userdata, over-long strings, tables nested too deep, entries past
-- the size cap) is dropped. `budget` is shared by the whole state of one panel.
local function cleanTable(raw, depth, budget)
    local out = {}
    local keys = {}
    for key in pairs(raw) do
        local tk = type(key)
        if (tk == "string" and #key <= Persistence.MAX_STATE_STRING) or finite(key) then
            keys[#keys + 1] = key
        else
            budget.dropped = budget.dropped + 1
        end
    end
    sortKeys(keys)                 -- so the entries kept under a cap do not depend on hash order
    for i = 1, #keys do
        local key = keys[i]
        local value = raw[key]
        local tv = type(value)
        if budget.left <= 0 then
            budget.dropped = budget.dropped + 1
        elseif tv == "boolean" or finite(value)
            or (tv == "string" and #value <= Persistence.MAX_STATE_STRING) then
            budget.left = budget.left - 1
            out[key] = value
        elseif tv == "table" and depth < Persistence.MAX_STATE_DEPTH then
            budget.left = budget.left - 1
            out[key] = cleanTable(value, depth + 1, budget)
        else
            budget.dropped = budget.dropped + 1
        end
    end
    return out
end

local function cleanState(raw, notes, id)
    if raw == nil then return {} end
    if type(raw) ~= "table" then
        notes[#notes + 1] = "panel " .. id .. ": state was not a table, reset"
        return {}
    end
    local budget = { left = Persistence.MAX_STATE_KEYS, dropped = 0 }
    local state = cleanTable(raw, 1, budget)
    if budget.dropped > 0 then
        notes[#notes + 1] = "panel " .. id .. ": dropped " .. Addon.formatInt(budget.dropped)
            .. " invalid state entries"
    end
    return state
end

local function cleanPanel(raw, notes, id)
    local entry = { locked = false, hidden = false, seen = 0 }
    local limit = Persistence.MAX_COORDINATE
    local positioned = POINTS[raw.point] and finite(raw.x) and finite(raw.y)
        and raw.x >= -limit and raw.x <= limit and raw.y >= -limit and raw.y <= limit
    if positioned then
        entry.point, entry.x, entry.y = raw.point, raw.x, raw.y
    elseif raw.point ~= nil or raw.x ~= nil or raw.y ~= nil then
        notes[#notes + 1] = "panel " .. id .. ": saved position was invalid, reset"
    end
    if type(raw.locked) == "boolean" then
        entry.locked = raw.locked
    elseif raw.locked ~= nil then
        notes[#notes + 1] = "panel " .. id .. ": lock flag was invalid, reset"
    end
    if type(raw.hidden) == "boolean" then
        entry.hidden = raw.hidden
    elseif raw.hidden ~= nil then
        notes[#notes + 1] = "panel " .. id .. ": hidden flag was invalid, reset"
    end
    if finite(raw.seen) and raw.seen >= 0 then entry.seen = floor(raw.seen) end
    entry.state = cleanState(raw.state, notes, id)
    return entry
end

-- Keep the `limit` most recently seen ids of `ids`; remove the rest from `panels`.
local function dropOldest(panels, ids, limit)
    if #ids <= limit then return 0 end
    table.sort(ids, function(a, b)
        local sa, sb = panels[a].seen, panels[b].seen
        if sa ~= sb then return sa > sb end
        return a < b
    end)
    local removed = 0
    for i = limit + 1, #ids do
        panels[ids[i]] = nil
        removed = removed + 1
    end
    return removed
end

-- Returns a valid database built from whatever was saved, plus notes on what was repaired.
function Persistence.validate(raw)
    local notes = {}
    if raw == nil then return fresh(), notes end
    if type(raw) ~= "table" then
        notes[#notes + 1] = "saved settings were corrupted (not a table) and were reset"
        return fresh(), notes
    end
    if raw.schemaVersion ~= Persistence.SCHEMA_VERSION then
        notes[#notes + 1] = "saved settings had an unknown schema version and were reset"
        return fresh(), notes
    end
    local db = fresh()
    if finite(raw.seq) and raw.seq >= 0 and raw.seq < 1e12 then db.seq = floor(raw.seq) end
    db.auraLengths = cleanLengths(raw.auraLengths)
    if type(raw.panels) ~= "table" then
        notes[#notes + 1] = "saved panel settings were corrupted and were reset"
        return db, notes
    end
    local ids, invalid = {}, 0
    for id, entry in pairs(raw.panels) do
        if validId(id) and type(entry) == "table" then
            db.panels[id] = cleanPanel(entry, notes, Addon.displayText(id, 40))
            ids[#ids + 1] = id
        else
            invalid = invalid + 1
        end
    end
    if invalid > 0 then
        notes[#notes + 1] = "dropped " .. Addon.formatInt(invalid) .. " invalid saved panel entries"
    end
    local removed = dropOldest(db.panels, ids, Persistence.MAX_STORED)
    if removed > 0 then
        notes[#notes + 1] = "dropped " .. Addon.formatInt(removed) .. " old saved panel entries"
    end
    return db, notes
end

-- Validate the SavedVariable and make the clean copy the live one. Safe to call again.
function Persistence.load()
    local db, notes = Persistence.validate(FrameCraftDB)
    db.seq = db.seq + 1
    current = db
    FrameCraftDB = db
    for i = 1, #notes do
        if i > 8 then break end
        Addon.note("saved", notes[i])
    end
    return db, notes
end

-- Learned buff lengths, or nil before the SavedVariables have loaded.
function Persistence.auraLengths()
    if current == nil then return nil end
    local db = Persistence.db()
    if type(db.auraLengths) ~= "table" then db.auraLengths = {} end
    return db.auraLengths
end

function Persistence.db()
    if current == nil or FrameCraftDB ~= current then Persistence.load() end
    return current
end

-- The settings entry of one panel, created with defaults when missing. Marks it as seen now.
function Persistence.panel(id)
    if not validId(id) then error("panel id must be a non-empty string", 2) end
    local db = Persistence.db()
    local entry = db.panels[id]
    if entry == nil then
        entry = { locked = false, hidden = false, state = {}, seen = db.seq }
        db.panels[id] = entry
    end
    entry.seen = db.seq
    return entry
end

function Persistence.peek(id)
    return Persistence.db().panels[id]
end

-- Settings of panels that are no longer deployed are kept for a while (so undoing a removal
-- in Studio brings position and ticks back), but only the newest MAX_RETIRED of them.
function Persistence.prune(deployed)
    local db = Persistence.db()
    local retired = {}
    for id in pairs(db.panels) do
        if not deployed[id] then retired[#retired + 1] = id end
    end
    return dropOldest(db.panels, retired, Persistence.MAX_RETIRED)
end

-- /framecraft reset: forget every position, lock, visibility flag and tick.
function Persistence.reset()
    local db = fresh()
    db.seq = 1
    current = db
    FrameCraftDB = db
    return db
end
