-- groups:
-- load: tests/lua/addon/wow_stubs.lua, addon/FrameCraft/files.txt
-- FrameCraftDB validation, corruption recovery and bounded retention.
local _, ns, T = ...
local Addon = ns.FrameCraft.Addon
local P = Addon.Persistence

local function load(saved)
    Addon.clearDiagnostics()
    FrameCraftDB = saved
    return P.load()
end

T.test("no saved variables yet gives a fresh database", function()
    local db, notes = load(nil)
    T.eq(db.schemaVersion, 1)
    T.eq(db.panels, {})
    T.eq(db.seq, 1)
    T.eq(notes, {})
    T.ok(FrameCraftDB == db, "the validated table is the one the client will save")
end)

T.test("valid settings survive a load unchanged", function()
    local db = load({
        schemaVersion = 1, seq = 7,
        panels = {
            ["3f9a1c2e"] = {
                point = "TOPLEFT", x = 310.5, y = 642, locked = true, hidden = false, seen = 7,
                state = { components = { goals = { checked = { ["Check mail"] = true } } } },
            },
            other = { point = "TOP", x = 500, y = 700, locked = false, hidden = true, state = {}, seen = 3 },
        },
    })
    T.eq(db.seq, 8, "the load counter moves on")
    T.eq(db.panels["3f9a1c2e"], {
        point = "TOPLEFT", x = 310.5, y = 642, locked = true, hidden = false, seen = 7,
        state = { components = { goals = { checked = { ["Check mail"] = true } } } },
    })
    T.eq(db.panels.other.point, "TOP")
    T.eq(db.panels.other.hidden, true)
    T.eq(#Addon.diagnostics, 0)
end)

T.test("nested renderer state written through the store survives load-time validation", function()
    -- contracts section 5.3: the renderer writes store.components[stateKey].checked[label] = true
    load(nil)
    local store = P.panel("gathering").state
    T.ok(store == FrameCraftDB.panels.gathering.state, "the store is the saved table itself, not a copy")
    store.components = { goals = { checked = {} } }
    store.components.goals.checked["Check mail"] = true
    store.components.goals.checked["Visit trainer\1" .. "2"] = true   -- repeated label key
    store.components["root/children:3"] = { checked = { ["Gather materials"] = true }, note = "x", n = 3 }

    local db, notes = P.load()                             -- what the next /reload does
    T.eq(notes, {})
    local state = db.panels.gathering.state
    T.eq(state.components.goals.checked["Check mail"], true)
    T.eq(state, {
        components = {
            goals = { checked = { ["Check mail"] = true, ["Visit trainer\1" .. "2"] = true } },
            ["root/children:3"] = { checked = { ["Gather materials"] = true }, note = "x", n = 3 },
        },
    })
    T.ok(P.panel("gathering").state == FrameCraftDB.panels.gathering.state)
end)

T.test("wrong field types are reset to defaults, the rest of the entry is kept", function()
    local db = load({
        schemaVersion = 1,
        panels = {
            a = { point = "CENTER", x = 10, y = 10, locked = "yes", hidden = 1, state = "ticks" },
            b = { point = "TOPLEFT", x = "left", y = 5, locked = true, state = { k = true } },
            c = { point = "TOPLEFT", x = 0 / 0, y = 5 },
            d = { point = "TOPLEFT", x = 1e9, y = 5, seen = "long ago" },
            e = { point = "TOPLEFT", x = math.huge, y = 5 },
        },
    })
    T.eq(db.panels.a, { locked = false, hidden = false, state = {}, seen = 0 })
    T.eq(db.panels.b, { locked = true, hidden = false, state = { k = true }, seen = 0 })
    T.eq(db.panels.c.x, nil)
    T.eq(db.panels.c.point, nil)
    T.eq(db.panels.d.x, nil, "a position far off screen is not restored")
    T.eq(db.panels.d.seen, 0)
    T.eq(db.panels.e.x, nil)
    T.ok(#Addon.diagnostics > 0, "repairs are noted for /framecraft status")
    T.ok(#Addon.diagnostics <= 8, "but the notes are bounded")
end)

T.test("a corrupted database is replaced safely", function()
    local corrupted = {
        "garbage", 42, true,
        { schemaVersion = 2, panels = { a = { locked = true } } },
        { schemaVersion = "1", panels = {} },
        { panels = { a = { locked = true } } },
    }
    for i = 1, #corrupted do
        local db, notes = load(corrupted[i])
        T.eq(db.schemaVersion, 1)
        T.eq(db.panels, {})
        T.eq(#notes, 1)
        T.ok(FrameCraftDB == db)
    end
    local db, notes = load({ schemaVersion = 1, seq = -3, panels = "none" })
    T.eq(db.panels, {})
    T.eq(db.seq, 1)
    T.eq(#notes, 1)
    db = load({ schemaVersion = 1, seq = 0 / 0 })
    T.eq(db.seq, 1)
end)

T.test("invalid panel entries are dropped", function()
    local panels = {
        good = { locked = true },
        [12] = { locked = true },
        [""] = { locked = true },
        [string.rep("x", 129)] = { locked = true },
        notATable = "locked",
    }
    local db, notes = load({ schemaVersion = 1, panels = panels })
    T.eq(db.panels, { good = { locked = true, hidden = false, state = {}, seen = 0 } })
    T.eq(#notes, 1)
end)

T.test("state keeps plain data and drops everything else", function()
    local deep = { level = 1 }
    local cursor = deep
    for i = 2, 12 do
        cursor.next = { level = i }
        cursor = cursor.next
    end
    local db = load({
        schemaVersion = 1,
        panels = {
            a = {
                state = {
                    flag = true, off = false, count = 3, name = "ore", [5] = "numbered",
                    fn = function() end,
                    nan = 0 / 0,
                    long = string.rep("x", 2000),
                    [true] = "boolean key",
                    [string.rep("k", 2000)] = true,
                    deep = deep,
                    nested = { ok = true, bad = function() end, inner = { text = "kept" } },
                },
            },
        },
    })
    local state = db.panels.a.state
    T.eq(state.flag, true)
    T.eq(state.off, false)
    T.eq(state.count, 3)
    T.eq(state.name, "ore")
    T.eq(state[5], "numbered")
    T.eq(state.fn, nil)
    T.eq(state.nan, nil)
    T.eq(state.long, nil)
    T.eq(state[true], nil)
    T.eq(state.nested, { ok = true, inner = { text = "kept" } })
    local depth, node = 0, state.deep
    while node do
        depth = depth + 1
        node = node.next
    end
    T.ok(depth >= 5 and depth < 12, "nesting is kept up to the depth cap, then cut")
end)

T.test("state size is capped", function()
    local big = {}
    for i = 1, 5000 do big["key" .. i] = true end
    local db = load({ schemaVersion = 1, panels = { a = { state = { components = { list = { checked = big } } } } } })
    local kept = 0
    for _ in pairs(db.panels.a.state.components.list.checked) do kept = kept + 1 end
    T.ok(kept > 1000 and kept <= P.MAX_STATE_KEYS)
end)

T.test("panel() creates defaults once and returns the live entry", function()
    local db = load(nil)
    local entry = P.panel("new-panel")
    T.eq(entry, { locked = false, hidden = false, state = {}, seen = db.seq })
    T.ok(P.panel("new-panel") == entry)
    T.ok(db.panels["new-panel"] == entry)
    T.ok(P.peek("new-panel") == entry)
    T.eq(P.peek("never-seen"), nil)
    T.raises(function() P.panel("") end)
    T.raises(function() P.panel(nil) end)
end)

T.test("settings of panels that are no longer deployed are kept, but only the newest", function()
    local panels = {}
    for i = 1, 30 do
        panels["retired" .. i] = { locked = true, seen = i }
    end
    panels.live = { locked = true, seen = 1 }
    load({ schemaVersion = 1, seq = 40, panels = panels })
    local removed = P.prune({ live = true })
    T.eq(removed, 10)
    local db = P.db()
    T.ok(db.panels.live, "a deployed panel is never pruned, however old")
    T.eq(db.panels.retired10, nil, "the oldest retired entries go first")
    T.ok(db.panels.retired11)
    T.ok(db.panels.retired30)
    T.eq(P.prune({ live = true }), 0)
end)

T.test("a deployed panel is marked as seen so it outlives older retired ones", function()
    load({ schemaVersion = 1, seq = 5, panels = { old = { seen = 1 } } })
    P.panel("old")
    T.eq(P.db().panels.old.seen, 6)
end)

T.test("a huge saved table is cut down on load", function()
    local panels = {}
    for i = 1, 300 do panels["p" .. i] = { seen = i } end
    local db, notes = load({ schemaVersion = 1, panels = panels })
    local count = 0
    for _ in pairs(db.panels) do count = count + 1 end
    T.eq(count, P.MAX_STORED)
    T.ok(db.panels.p300, "the most recently seen entries are the ones kept")
    T.eq(db.panels.p1, nil)
    T.eq(#notes, 1)
end)

T.test("reset forgets everything", function()
    load({ schemaVersion = 1, seq = 9, panels = { a = { locked = true, state = { k = true } } } })
    local db = P.reset()
    T.eq(db, { schemaVersion = 1, seq = 1, panels = {}, auraLengths = {} })
    T.ok(FrameCraftDB == db)
    T.ok(P.db() == db)
end)

T.test("db() notices when the saved variable was replaced behind its back", function()
    load(nil)
    FrameCraftDB = { schemaVersion = 1, panels = { swapped = { locked = true } } }
    T.eq(P.db().panels.swapped.locked, true)
    T.ok(FrameCraftDB == P.db())
end)

T.test("learned buff lengths are kept and cleaned", function()
    local db = load({ schemaVersion = 1, seq = 1, panels = {}, auraLengths = {
        ["Seal of Fury"] = 30, ["Righteous Fury"] = 1800, [""] = 5, bad = "x", huge = 1e9, [7] = 4 } })
    T.eq(db.auraLengths, { ["Seal of Fury"] = 30, ["Righteous Fury"] = 1800 })
    T.ok(P.auraLengths() == db.auraLengths)
    T.eq(load({ schemaVersion = 1, seq = 1, panels = {} }).auraLengths, {})
end)
