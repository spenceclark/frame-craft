-- groups:
-- load: tests/lua/addon/wow_stubs.lua, addon/FrameCraft/files.txt
-- Main.lua: reading Generated.lua defensively, the Gate A fallback panel, renderer wiring,
-- slash commands and what survives a /reload. No shared renderer is loaded in this file: the
-- renderer tests below install a small fake at ns.FrameCraft.Renderer.
local _, ns, T = ...
local W = WowStubs
local Addon = ns.FrameCraft.Addon
local DIAG = Addon.DIAGNOSTIC_PANEL_ID

local GATHERING = 'root = Panel("Gathering", [gold])\ngold = GoldBalance("Gold")\n'

local function generated(panels, revision)
    return {
        schemaVersion = 1, libraryVersion = "1.0.0", revision = revision or "20261218T141500Z-3f9a1c2e",
        panels = panels or { { id = "p1", title = "Gathering", source = GATHERING } },
    }
end

-- A fresh login: what the client does on start and on every /reload.
local function boot(gen, saved)
    Addon.stop()
    Addon.clearDiagnostics()
    W.reset()
    FrameCraftDB = saved
    ns.generated = gen
    W.fire("ADDON_LOADED", "FrameCraft")
    W.fire("PLAYER_LOGIN")
    W.advance(0.5)
    return Addon.state
end

local function reload(gen)
    return boot(gen, FrameCraftDB)
end

local function visibleText()
    local parts = {}
    for i = 1, #W.regions do
        local region = W.regions[i]
        if region.objectType == "FontString" and type(region.text) == "string" and region.text ~= ""
            and W.isVisible(region) then
            parts[#parts + 1] = region.text
        end
    end
    return table.concat(parts, "\n")
end

local function has(text, needle)
    return string.find(text, needle, 1, true) ~= nil
end

local function printed()
    return table.concat(W.printed, "\n")
end

local function slash(message)
    W.printed = {}
    SlashCmdList.FRAMECRAFT(message)
    return printed()
end

-- A stand-in for the shared renderer that draws one text widget through the real toolkit.
local function withFakeRenderer(fn)
    local log = { created = {} }
    local Renderer = {}
    Renderer.__index = Renderer
    function Renderer.new(opts)
        local self = setmetatable({ opts = opts }, Renderer)
        log.created[#log.created + 1] = self
        if has(opts.title, "ThrowsInNew") then
            opts.toolkit:createRoot(opts.panelId)          -- leaves a half-built window behind
            error("renderer exploded in new")
        end
        return self
    end
    function Renderer:setSource(source)
        local opts = self.opts
        self.source = source
        if has(source, "NOROOT") then
            return { fatal = true, errors = { { code = "unknown-component", message = "unknown component Foo|bar" } } }
        end
        self.root = opts.toolkit:createRoot(opts.panelId)
        if has(source, "BOOM") then error("renderer exploded in setSource") end
        opts.toolkit:setRootProps(self.root, { title = opts.title })
        local widget = opts.toolkit:create(self.root, "text", "root#text")
        opts.toolkit:setProps(widget, { text = "drawn:" .. opts.panelId, size = 12 })
        opts.toolkit:setRect(widget, 10, 10, 200, 14)
        opts.toolkit:setRootSize(self.root, 220, 34)
        self.token = opts.data:subscribe("money", nil, function() end)
        opts.store.components = opts.store.components or {}
        if opts.onDiagnostics then opts.onDiagnostics({ root = {}, errors = {} }) end
        return { root = {}, errors = { { severity = "warning", message = "just a warning" } } }
    end
    function Renderer:flush()
        if has(self.source, "FLUSHFAIL") then
            self.opts.onError("paint failed")
            return false
        end
        return true
    end
    function Renderer:destroy()
        self.destroyed = true
        if self.token then self.opts.data:unsubscribe(self.token) end
        if self.root then self.opts.toolkit:destroyRoot(self.root) end
    end
    ns.FrameCraft.Renderer = Renderer
    ns.OpenUI = { new = function() end }
    ns.FrameCraftLibrary = { version = "1.0.0" }
    local ok, err = pcall(fn, log)
    Addon.stop()
    ns.FrameCraft.Renderer, ns.OpenUI, ns.FrameCraftLibrary = nil, nil, nil
    if not ok then error(err, 0) end
end

-- Gate A: no renderer ---------------------------------------------------------------------

T.test("without the renderer a diagnostic panel shows the revision and the panel titles", function()
    local state = boot(generated({
        { id = "p1", title = "Gathering", source = GATHERING },
        { id = "p2", title = "Evening checklist", source = GATHERING },
    }))
    T.eq(state.rendererLoaded, false)
    T.eq(state.rendered, 0)
    T.eq(#state.entries, 2)
    local root = Addon.toolkit:getRoot(DIAG)
    T.ok(root and W.isVisible(root.frame), "the diagnostic window is on screen")
    local text = visibleText()
    T.ok(has(text, "Revision: 20261218T141500Z-3f9a1c2e"))
    T.ok(has(text, "- Gathering"))
    T.ok(has(text, "- Evening checklist"))
    T.ok(has(text, "Deployed panels (2)"))
    T.ok(has(text, "not part of this build"))
    T.ok(has(printed(), "revision 20261218T141500Z-3f9a1c2e, 0 of 2 panels drawn"))
    T.eq(W.errors, {})
end)

T.test("replacing Generated.lua and reloading visibly changes the panel", function()
    boot(generated(nil, "rev-one"))
    T.ok(has(visibleText(), "Revision: rev-one"))
    reload(generated({ { id = "p9", title = "Brand new panel", source = GATHERING } }, "rev-two"))
    local text = visibleText()
    T.ok(has(text, "Revision: rev-two"))
    T.ok(not has(text, "rev-one"))
    T.ok(has(text, "- Brand new panel"))
    T.eq(Addon.toolkit.built.root, 1, "the window frame is reused, not created again")
end)

T.test("the diagnostic panel shows live gold and bags and updates in place", function()
    boot(generated())
    local text = visibleText()
    T.ok(has(text, "Gold: 123g 45s 67c"))
    T.ok(has(text, "Bags: 20 / 30"))
    local framesBefore = #W.frames
    W.game.money = 20000
    W.game.bags[0].free = 4
    W.fire("PLAYER_MONEY")
    W.fire("BAG_UPDATE_DELAYED")
    W.advance(0.5)
    text = visibleText()
    T.ok(has(text, "Gold: 2g 0s 0c"))
    T.ok(has(text, "Bags: 26 / 30"))
    T.eq(#W.frames, framesBefore, "updated in place: no new frames")
    W.game.money = W.secret()                              -- hidden means unknown, never zero
    W.fire("PLAYER_MONEY")
    W.advance(0.5)
    T.ok(has(visibleText(), "Gold: --"))
    T.eq(W.errors, {})
end)

T.test("the diagnostic tick box is saved and restored across a reload", function()
    boot(generated())
    local widget
    for candidate in pairs(Addon.toolkit:getRoot(DIAG).widgets) do
        if candidate.kind == "check" then widget = candidate end
    end
    T.eq(widget.button.checked, false)
    W.click(widget.button)
    T.eq(FrameCraftDB.panels[DIAG].state.selfTest, true)
    reload(generated())
    for candidate in pairs(Addon.toolkit:getRoot(DIAG).widgets) do
        if candidate.kind == "check" then widget = candidate end
    end
    T.eq(widget.button.checked, true)
    T.eq(widget.mark.shown, true)
end)

-- defensive reading of Generated.lua ------------------------------------------------------

T.test("one invalid panel among valid ones is skipped without an error", function()
    local state = boot(generated({
        { id = "ok-1", title = "First", source = GATHERING },
        { id = 5, title = "Numeric id", source = GATHERING },
        "not a table",
        { id = "empty", title = "Empty source", source = "" },
        { id = "ok-1", title = "Duplicate", source = GATHERING },
        { id = "notitle", source = GATHERING },
        { id = "big", title = "Too big", source = string.rep("x", 65537) },
        { id = "fn", title = "Function source", source = function() end },
        { id = "ok-2", title = "", source = GATHERING },
    }))
    T.eq(#state.entries, 2)
    T.eq({ state.entries[1].title, state.entries[2].title }, { "First", "Untitled" })
    T.eq(#state.skipped, 7)
    T.eq(state.skipped[1].reason, "missing or invalid id")
    T.eq(state.skipped[2].reason, "not a panel entry")
    T.eq(state.skipped[3].reason, "no source")
    T.eq(state.skipped[4].reason, "duplicate id")
    T.eq(state.skipped[5].reason, "title is not text")
    T.eq(state.skipped[6].reason, "source is larger than 64 KiB")
    T.eq(state.skipped[7].reason, "no source")
    T.eq(W.errors, {}, "bad data is not a Lua error")
    local chat = printed()
    T.ok(has(chat, "skipped panel 2: missing or invalid id"))
    T.ok(has(chat, "more problems, see /framecraft status"), "chat output is bounded")
    local status = slash("status")
    T.ok(has(status, "2 panels deployed, 0 drawn, 7 skipped"))
    T.ok(has(status, "skipped 4 (Empty source): no source"))
    T.ok(has(visibleText(), "Skipped panel 4 (Empty source): no source"))
end)

T.test("a missing, foreign or malformed Generated.lua never errors", function()
    local cases = {
        { nil, "did not load" },
        { "a string", "did not load" },
        { { schemaVersion = 2, revision = "future", panels = {} }, "schema" },
        { { schemaVersion = 1, revision = "broken", panels = "none" }, "no panel list" },
        { { schemaVersion = 1, revision = 12, libraryVersion = {}, panels = {} }, "None." },
    }
    for i = 1, #cases do
        local state = boot(cases[i][1])
        T.eq(#state.entries, 0)
        T.ok(Addon.toolkit:getRoot(DIAG), "case " .. i .. " still shows the diagnostic panel")
        T.ok(has(visibleText(), cases[i][2]), "case " .. i .. " explains itself")
        T.eq(W.errors, {})
    end
    T.eq(boot({ schemaVersion = 2, revision = "future", panels = {} }).revision, "future")
    T.eq(boot({ schemaVersion = 1, revision = 12, panels = {} }).revision, "none")
end)

T.test("at most 20 panels are read", function()
    local panels = {}
    for i = 1, 26 do
        panels[i] = { id = "panel-" .. i, title = "Panel " .. i, source = GATHERING }
    end
    local state = boot(generated(panels))
    T.eq(#state.entries, 20)
    T.eq(state.ignored, 6)
    T.ok(has(slash("status"), "6 more panels ignored (limit 20)"))
end)

T.test("titles and revisions are shown as data, never as UI escape codes", function()
    local state = boot(generated({
        { id = "p1", title = "|cffff0000Red|r |TInterface\\Icons\\x:0|t", source = GATHERING },
    }, "rev|Hhack|h"))
    T.eq(state.revision, "rev||Hhack||h")
    T.eq(state.entries[1].title, "||cffff0000Red||r ||TInterface\\Icons\\x:0||t")
    T.ok(has(printed(), "revision rev||Hhack||h"))
    local text = visibleText()
    T.ok(has(text, "Revision: rev||Hhack||h"))
    T.ok(has(text, "- ||cffff0000Red||r"))
    T.ok(not has(text, "||||"), "escaped exactly once")
    T.ok(not string.find(string.gsub(text, "||", ""), "|", 1, true), "no single pipe is drawn")
end)

-- saved variables -------------------------------------------------------------------------

T.test("corrupted SavedVariables are replaced and the addon still starts", function()
    local shapes = {
        "garbage", 7, { schemaVersion = 99 }, { schemaVersion = 1, panels = 5 },
        { schemaVersion = 1, panels = { [DIAG] = "broken", p1 = { state = 3, x = "a", point = {} } } },
    }
    for i = 1, #shapes do
        local state = boot(generated(), shapes[i])
        T.eq(type(FrameCraftDB), "table")
        T.eq(FrameCraftDB.schemaVersion, 1)
        T.eq(type(FrameCraftDB.panels), "table")
        T.ok(Addon.toolkit:getRoot(DIAG), "shape " .. i .. " still shows a window")
        T.ok(#state.entries == 1)
        T.eq(W.errors, {})
    end
    boot(generated(), "garbage")
    T.ok(has(slash("status"), "saved settings were corrupted"))
end)

T.test("window position, lock and visibility survive a reload", function()
    boot(generated())
    local root = Addon.toolkit:getRoot(DIAG)
    T.ok(W.drag(root.frame, 420, 610))
    slash("lock")
    T.eq(FrameCraftDB.panels[DIAG].locked, true)
    reload(generated())
    root = Addon.toolkit:getRoot(DIAG)
    T.eq({ root.frame:GetLeft(), root.frame:GetTop() }, { 420, 610 })
    T.eq(root.frame.mouseEnabled, false, "still locked")
    slash("hide")
    reload(generated())
    T.eq(Addon.toolkit:getRoot(DIAG).frame.shown, false, "still hidden")
    slash("show")
    T.eq(Addon.toolkit:getRoot(DIAG).frame.shown, true)
end)

T.test("settings of removed panels are kept for a while and bounded", function()
    local saved = { schemaVersion = 1, seq = 50, panels = {} }
    for i = 1, 40 do
        saved.panels["gone-" .. i] = { locked = true, seen = i, state = { components = { c = { checked = { a = true } } } } }
    end
    boot(generated(), saved)
    local kept = 0
    for id in pairs(FrameCraftDB.panels) do
        if string.sub(id, 1, 5) == "gone-" then kept = kept + 1 end
    end
    T.eq(kept, Addon.Persistence.MAX_RETIRED)
    T.ok(FrameCraftDB.panels["gone-40"], "the most recent ones are kept, with their state")
    T.eq(FrameCraftDB.panels["gone-40"].state.components.c.checked.a, true)
    T.eq(FrameCraftDB.panels["gone-1"], nil)
end)

-- renderer wiring -------------------------------------------------------------------------

T.test("each valid panel gets a renderer with the native toolkit, data source and saved store", function()
    withFakeRenderer(function(log)
        local state = boot(generated({
            { id = "p1", title = "Gathering", source = GATHERING },
            { id = "p2", title = "Second", source = GATHERING .. "-- two\n" },
        }))
        T.eq(state.rendererLoaded, true)
        T.eq(state.rendered, 2)
        T.eq(#log.created, 2)
        local first = log.created[1]
        T.eq(first.opts.panelId, "p1")
        T.eq(first.opts.title, "Gathering")
        T.ok(first.opts.toolkit == Addon.toolkit)
        T.ok(first.opts.data == Addon.data)
        T.ok(first.opts.library == ns.FrameCraftLibrary)
        T.ok(first.opts.store == FrameCraftDB.panels.p1.state, "the store is the saved table itself")
        T.eq(type(first.opts.onError), "function")
        T.eq(type(first.opts.onDiagnostics), "function")
        T.eq(first.source, GATHERING)
        T.eq(log.created[2].source, GATHERING .. "-- two\n")
        T.ok(has(visibleText(), "drawn:p1"))
        T.ok(has(visibleText(), "drawn:p2"))
        T.eq(Addon.toolkit:getRoot(DIAG), nil, "no diagnostic panel when panels are drawn")
        T.ok(has(printed(), "2 of 2 panels drawn"))
        T.eq(W.errors, {})
        local status = slash("status")
        T.ok(has(status, "2 panels deployed, 2 drawn, 0 skipped; renderer loaded"))
        T.ok(has(status, "1. Gathering: shown, unlocked, 1 warnings"))
    end)
end)

T.test("a panel whose renderer throws is skipped, cleaned up and reported; the others draw", function()
    withFakeRenderer(function(log)
        local state = boot(generated({
            { id = "good", title = "Good", source = GATHERING },
            { id = "bad-new", title = "ThrowsInNew", source = GATHERING },
            { id = "bad-source", title = "Bad source", source = "BOOM" },
            { id = "bad-flush", title = "Bad flush", source = "FLUSHFAIL" },
            { id = "no-root", title = "No root", source = "NOROOT" },
            { id = "good-2", title = "Also good", source = GATHERING },
        }))
        T.eq(state.rendered, 2)
        T.eq(state.entries[1].status, "rendered")
        T.eq(state.entries[6].status, "rendered")
        for i = 2, 5 do T.eq(state.entries[i].status, "failed", "entry " .. i) end
        T.ok(has(state.entries[2].reason, "renderer exploded in new"))
        T.ok(has(state.entries[3].reason, "renderer exploded in setSource"))
        T.ok(has(state.entries[4].reason, "drawing failed: paint failed"))
        T.eq(state.entries[5].reason, "nothing to draw: unknown component Foo||bar")
        -- no half-built windows stay behind
        T.eq(Addon.toolkit:getRoot("bad-new"), nil)
        T.eq(Addon.toolkit:getRoot("bad-source"), nil)
        T.eq(Addon.toolkit:getRoot("bad-flush"), nil)
        T.eq(Addon.toolkit:getRoot("no-root"), nil)
        T.ok(Addon.toolkit:getRoot("good") and Addon.toolkit:getRoot("good-2"))
        T.eq(log.created[3].destroyed, true)
        T.eq(log.created[4].destroyed, true)
        -- Lua errors reach the client's error handler (BugSack); bad definitions do not
        T.eq(#W.errors, 3)
        T.ok(has(W.errors[1], "renderer exploded in new"))
        local status = slash("status")
        T.ok(has(status, "6 panels deployed, 2 drawn, 0 skipped"))
        T.ok(has(status, "5. No root: not drawn, nothing to draw"))
        T.ok(has(printed(), "note ("))
    end)
end)

T.test("when every panel fails the diagnostic panel explains why", function()
    withFakeRenderer(function()
        local state = boot(generated({ { id = "x", title = "Broken", source = "NOROOT" } }))
        T.eq(state.rendered, 0)
        local text = visibleText()
        T.ok(has(text, "None of the deployed panels could be drawn."))
        T.ok(has(text, "- Broken (nothing to draw: unknown component Foo||bar)"))
        state = boot(generated({}))
        T.ok(has(visibleText(), "No panels are deployed."))
    end)
end)

T.test("redeploying the same id keeps position and state; a new id starts fresh", function()
    withFakeRenderer(function(log)
        boot(generated({ { id = "stable-id", title = "Gathering", source = GATHERING } }, "rev-1"))
        local root = Addon.toolkit:getRoot("stable-id")
        T.ok(W.drag(root.frame, 333, 444))
        log.created[1].opts.store.components.goals = { checked = { ["Check mail"] = true } }

        reload(generated({ { id = "stable-id", title = "Gathering v2", source = GATHERING .. "-- edited\n" } }, "rev-2"))
        root = Addon.toolkit:getRoot("stable-id")
        T.eq({ root.frame:GetLeft(), root.frame:GetTop() }, { 333, 444 })
        local store = log.created[2].opts.store
        T.eq(store.components.goals.checked["Check mail"], true)
        T.eq(log.created[2].opts.title, "Gathering v2")
        T.eq(log.created[1].destroyed, true, "the old renderer was torn down")

        reload(generated({ { id = "other-id", title = "Gathering", source = GATHERING } }, "rev-3"))
        T.eq(log.created[3].opts.store.components.goals, nil)
        T.eq(FrameCraftDB.panels["other-id"].x, nil)
        T.ok(FrameCraftDB.panels["stable-id"], "the removed panel's settings are retained for undo")
    end)
end)

T.test("a library version mismatch is noted but the panel is still tried", function()
    withFakeRenderer(function()
        local gen = generated()
        gen.libraryVersion = "2.0.0"
        local state = boot(gen)
        T.eq(state.rendered, 1)
        T.ok(has(slash("status"), "deployed for library 2.0.0 but this addon has library 1.0.0"))
    end)
end)

-- slash commands --------------------------------------------------------------------------

T.test("/framecraft status reports revision, library version, counts and help", function()
    boot(generated())
    local status = slash("status")
    T.ok(has(status, "version 0.1.0, revision 20261218T141500Z-3f9a1c2e, library 1.0.0"))
    T.ok(has(status, "1 panels deployed, 0 drawn, 0 skipped; renderer not in this build"))
    T.ok(has(status, "1. Gathering: deployed, waiting for the renderer"))
    T.ok(has(slash(""), "commands: status, lock, unlock"))
    T.ok(has(slash("help"), "commands:"))
    T.ok(has(slash("dance"), "commands:"))
    T.ok(has(slash("  STATUS  "), "version 0.1.0"), "case and spaces do not matter")
    T.eq(SLASH_FRAMECRAFT1, "/framecraft")
end)

T.test("/fc is only claimed when nobody else has it", function()
    SLASH_FRAMECRAFT2 = nil
    boot(generated())
    T.eq(SLASH_FRAMECRAFT2, "/fc")
    SLASH_FRAMECRAFT2 = nil
    SlashCmdList.FASTCAST = function() end
    SLASH_FASTCAST1 = "/fastcast"
    SLASH_FASTCAST2 = "/FC"
    local ok, err = pcall(function()
        boot(generated())
        T.eq(SLASH_FRAMECRAFT2, nil)
    end)
    SlashCmdList.FASTCAST, SLASH_FASTCAST1, SLASH_FASTCAST2 = nil, nil, nil
    if not ok then error(err, 0) end
end)

T.test("lock, unlock, show, hide and toggle act on the drawn panels", function()
    withFakeRenderer(function()
        boot(generated({
            { id = "p1", title = "Gathering", source = GATHERING },
            { id = "p2", title = "Goals for tonight", source = GATHERING },
        }))
        local one, two = Addon.toolkit:getRoot("p1"), Addon.toolkit:getRoot("p2")
        slash("lock")
        T.eq({ one.frame.mouseEnabled, two.frame.mouseEnabled }, { false, false })
        T.eq(FrameCraftDB.panels.p2.locked, true)
        T.ok(has(slash("unlock"), "drag them to move"))
        T.eq({ one.frame.mouseEnabled, two.frame.mouseEnabled }, { true, true })
        slash("hide")
        T.eq({ one.frame.shown, two.frame.shown }, { false, false })
        slash("show")
        T.eq({ one.frame.shown, two.frame.shown }, { true, true })

        T.ok(has(slash("toggle goals"), "Goals for tonight hidden"))
        T.eq({ one.frame.shown, two.frame.shown }, { true, false })
        T.eq(FrameCraftDB.panels.p2.hidden, true)
        T.ok(has(slash("toggle GOALS FOR TONIGHT"), "Goals for tonight shown"))
        T.ok(has(slash("toggle p1"), "Gathering hidden"))
        T.eq(one.frame.shown, false)
        T.ok(has(slash("toggle g"), "more than one panel matches"))
        T.ok(has(slash("toggle nothing like this"), "no panel matches"))
        T.ok(has(slash("toggle"), "no panel matches"))
        T.ok(has(slash("status"), "1. Gathering: hidden, unlocked"))
    end)
end)

T.test("/framecraft reset clears saved settings and rebuilds the panels", function()
    withFakeRenderer(function(log)
        boot(generated({ { id = "p1", title = "Gathering", source = GATHERING } }))
        local root = Addon.toolkit:getRoot("p1")
        W.drag(root.frame, 100, 200)
        slash("lock")
        slash("hide")
        log.created[1].opts.store.components.goals = { checked = { a = true } }
        T.ok(has(slash("reset"), "were reset"))
        T.eq(FrameCraftDB.schemaVersion, 1)
        local entry = FrameCraftDB.panels.p1
        T.eq({ entry.x, entry.locked, entry.hidden }, { nil, false, false })
        T.eq(entry.state.components.goals, nil)
        root = Addon.toolkit:getRoot("p1")
        T.ok(root and root.frame.shown and root.frame.mouseEnabled)
        T.eq(#log.created, 2, "the panel was rebuilt on a fresh store")
        T.ok(log.created[2].opts.store == entry.state)
        T.eq(log.created[1].destroyed, true)
    end)
end)

T.test("commands before login are refused politely", function()
    Addon.stop()
    W.reset()
    T.ok(has(slash("status"), "not ready yet"))
    T.ok(has(slash("reset"), "not ready yet"))
end)

T.test("the addon loaded after login starts straight away, and only once", function()
    Addon.stop()
    Addon.clearDiagnostics()
    W.reset()
    W.loggedIn = true
    FrameCraftDB = nil
    ns.generated = generated()
    W.fire("ADDON_LOADED", "SomeOtherAddon")
    T.eq(Addon.started, false)
    W.fire("ADDON_LOADED", "FrameCraft")
    T.eq(Addon.started, true)
    local windows = Addon.toolkit.built.root
    W.fire("PLAYER_LOGIN")
    W.fire("ADDON_LOADED", "FrameCraft")
    T.eq(Addon.toolkit.built.root, windows)
    T.eq(#W.printed, 1, "one login line")
end)

T.test("stopping returns every frame to the pools and leaves no listeners", function()
    withFakeRenderer(function()
        boot(generated())
        local toolkit = Addon.toolkit
        T.ok(toolkit.liveWidgets > 0)
        Addon.stop()
        T.eq(toolkit.liveWidgets, 0)
        T.eq(next(toolkit.roots), nil)
        T.eq(W.fire("PLAYER_MONEY"), 0)
        T.eq(W.fire("BAG_UPDATE_DELAYED"), 0)
        T.eq(Addon.started, false)
    end)
end)
