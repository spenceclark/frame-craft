-- groups: openui,library,framecraft
-- load: tests/lua/addon/wow_stubs.lua, addon/FrameCraft/files.txt
-- The shared renderer core driving the native toolkit and data source: the consumer side of
-- docs/contracts.md sections 5.1 and 5.2. The view tests use hand-built trees, so they hold
-- whatever state the OpenUI parser is in; the last tests go through Main.lua end to end.
local _, ns, T = ...
local W = WowStubs
local FC = ns.FrameCraft
local Addon = FC.Addon

local function node(kind, path, props, statementId)
    return { type = kind, path = path, props = props or {}, statementId = statementId }
end

local function gathering(withStone)
    local materials = {
        node("Text", "root/c3/c1", { content = "Materials", size = 16, color = "gold" }, "heading"),
        node("ItemTracker", "root/c3/c2", { itemId = 3858, goal = 50 }, "ore"),
    }
    if withStone then
        materials[#materials + 1] = node("ItemTracker", "root/c3/c3", { itemId = 7912, goal = 20 }, "stone")
    end
    return node("Panel", "root", {
        title = "Gathering dashboard",
        width = 320,
        children = {
            node("Row", "root/c1", { children = {
                node("GoldBalance", "root/c1/c1", { label = "Gold" }, "gold"),
                node("BagCapacity", "root/c1/c2", { label = "Bags" }, "bags"),
            } }, "overview"),
            node("Column", "root/c3", { children = materials }, "materials"),
            node("ProgressBar", "root/c5", { label = "Rep grind", value = 30, maximum = 120 }, "grind"),
            node("Checklist", "root/c4", {
                title = "Tonight", items = { "Visit trainer", "Gather materials", "Check mail" },
            }, "goals"),
        },
    }, "root")
end

local views = {}

local function setup(store)
    for i = 1, #views do views[i].view:destroy() views[i].data:destroy() end
    views = {}
    W.reset()
    local errors = {}
    local report = function(where, err) errors[#errors + 1] = tostring(where) .. ": " .. tostring(err) end
    local toolkit = Addon.NativeToolkit.new({ onError = report })
    local data = Addon.NativeData.new({ onError = report })
    local view = FC.View.new({
        toolkit = toolkit, data = data, store = store or {}, panelId = "p1", title = "Fallback",
        onError = function(message) errors[#errors + 1] = "view: " .. tostring(message) end,
    })
    views[1] = { view = view, data = data }
    return view, toolkit, data, errors
end

-- Widget keys are opaque to a toolkit, so the tests find widgets by what they show.
local function widgetsByKey(toolkit)
    local byKey = {}
    for widget in pairs(toolkit:getRoot("p1").widgets) do byKey[widget.key] = widget end
    return byKey
end

local function textWidget(toolkit, text)
    local found
    for widget in pairs(toolkit:getRoot("p1").widgets) do
        if widget.kind == "text" and widget.fontString.text == text then
            if found then error("two text widgets show '" .. text .. "'") end
            found = widget
        end
    end
    return found
end

local function hasText(toolkit, text)
    for widget in pairs(toolkit:getRoot("p1").widgets) do
        if widget.kind == "text" and widget.fontString.text == text then return true end
    end
    return false
end

local function checkWidget(toolkit, label)
    for widget in pairs(toolkit:getRoot("p1").widgets) do
        if widget.kind == "check" and widget.fontString.text == label then return widget end
    end
    return nil
end

-- The bar drawn directly under the text widget showing `countText` (label, count, bar meters).
local function barUnder(toolkit, countText)
    local count = textWidget(toolkit, countText)
    if not count then return nil end
    local best, bestGap
    for widget in pairs(toolkit:getRoot("p1").widgets) do
        if widget.kind == "bar" then
            local gap = -widget.frame.points[1].y - (-count.frame.points[1].y)
            local right = widget.frame.points[1].x + widget.frame.width
            local inColumn = count.frame.points[1].x >= widget.frame.points[1].x - 0.01
                and count.frame.points[1].x + count.frame.width <= right + 0.01
            if gap > 0 and inColumn and (not bestGap or gap < bestGap) then best, bestGap = widget, gap end
        end
    end
    return best
end

T.test("the view draws the gathering dashboard through the native toolkit", function()
    local view, toolkit, _, errors = setup()
    view:setTree(gathering(true), true)
    T.eq(toolkit:getRoot("p1"), nil, "nothing is drawn before the next frame")
    W.advance(0)
    T.eq(errors, {})
    local root = toolkit:getRoot("p1")
    T.ok(root and W.isVisible(root.frame))
    T.eq(root.titleText.text, "Gathering dashboard")
    T.eq(root.content.width, 320)
    T.ok(root.content.height > 100)
    T.eq(root.frame.height, root.content.height + Addon.NativeToolkit.THEME.titleHeight)

    for _, text in ipairs({ "Gold", "123g 45s 67c", "Bags", "20 / 30", "Materials", "Mithril Ore",
        "12 / 50", "Item 7912", "0 / 20", "Rep grind", "30 / 120", "Tonight" }) do
        T.ok(hasText(toolkit, text), "shows '" .. text .. "'")
    end
    T.eq(textWidget(toolkit, "123g 45s 67c").fontString.justifyH, "RIGHT")
    T.eq(textWidget(toolkit, "Materials").fontString.fontSize, 16)
    T.eq(textWidget(toolkit, "Materials").fontString.textColor, { 1, 0.82, 0, 1 },
        "named colour reaches the font string")
    local bagBar, oreBar, grindBar = barUnder(toolkit, "20 / 30"), barUnder(toolkit, "12 / 50"),
        barUnder(toolkit, "30 / 120")
    T.eq({ bagBar.frame.value, bagBar.frame.max }, { 20, 30 })
    T.eq({ oreBar.frame.value, oreBar.frame.max }, { 12, 50 })
    T.eq({ grindBar.frame.value, grindBar.frame.max }, { 30, 120 })
    for _, label in ipairs({ "Visit trainer", "Gather materials", "Check mail" }) do
        local check = checkWidget(toolkit, label)
        T.ok(check, "tick box '" .. label .. "'")
        T.eq(check.button.checked, false)
    end

    local w = widgetsByKey(toolkit)
    -- every widget sits inside the content area the layout asked for
    for key, widget in pairs(w) do
        local frame = widget.frame
        local p = frame.points[1]
        T.eq(#frame.points, 1, key)
        T.ok(p.relativeTo == root.content, key)
        T.ok(p.x >= 0 and -p.y >= 0, key .. " starts inside")
        T.ok(p.x + frame.width <= root.content.width + 0.01, key .. " fits the width")
        T.ok(-p.y + frame.height <= root.content.height + 0.01, key .. " fits the height")
        T.ok(W.isVisible(frame), key .. " is visible")
    end
end)

T.test("gold, bag and item changes update the same widgets in place", function()
    local view, toolkit, data, errors = setup()
    view:setTree(gathering(true), true)
    W.advance(0)
    local before = widgetsByKey(toolkit)
    local framesBefore, regionsBefore = #W.frames, #W.regions

    W.game.money = 987654321
    W.game.bags[0].free = 2
    W.game.items[3858].count = 50
    W.game.items[7912].cached = true
    W.game.items[7912].count = 3
    W.fire("PLAYER_MONEY")
    W.fire("BAG_UPDATE_DELAYED")
    W.fire("GET_ITEM_INFO_RECEIVED", 7912, true)
    T.ok(hasText(toolkit, "123g 45s 67c"), "not before the debounce")
    W.advance(0.5)
    T.eq(errors, {})
    T.eq(data.notifications, 1, "one debounced pass for the whole burst")

    local after = widgetsByKey(toolkit)
    for key, widget in pairs(before) do
        T.ok(after[key] == widget, key .. " is the same widget")
    end
    T.eq(#W.frames, framesBefore, "no frame was created")
    T.eq(#W.regions, regionsBefore, "no texture or font string was created")
    for _, text in ipairs({ "98,765g 43s 21c", "28 / 30", "50 / 50", "Solid Stone", "3 / 20" }) do
        T.ok(hasText(toolkit, text), "now shows '" .. text .. "'")
    end
    T.ok(not hasText(toolkit, "123g 45s 67c"))
    T.ok(not hasText(toolkit, "Item 7912"))
    T.eq(barUnder(toolkit, "28 / 30").frame.value, 28)
    T.eq(barUnder(toolkit, "50 / 50").frame.value, 50)
end)

T.test("hidden or unavailable game values show as unknown, never as zero", function()
    local view, toolkit = setup()
    W.game.money = W.secret()
    W.game.bags[1].free = W.secret()
    W.game.items[3858].count = W.secret()
    view:setTree(gathering(false), true)
    W.advance(0)
    local unknown, bars = 0, 0
    for widget in pairs(toolkit:getRoot("p1").widgets) do
        if widget.kind == "text" and widget.fontString.text == FC.Theme.unknown then unknown = unknown + 1 end
        if widget.kind == "bar" and widget.frame.value == 0 then bars = bars + 1 end
    end
    T.eq(unknown, 3, "gold, bags and the item count are all unknown")
    T.ok(bars >= 2, "their bars are empty")
    T.ok(not hasText(toolkit, "0c") and not hasText(toolkit, "0 / 50"), "never a made-up zero")
end)

T.test("ticking a checklist item writes nested state into the store and survives a reload", function()
    Addon.clearDiagnostics()
    FrameCraftDB = nil
    Addon.Persistence.load()
    local store = Addon.Persistence.panel("p1").state
    local view, toolkit, _, errors = setup(store)
    view:setTree(gathering(false), true)
    W.advance(0)
    local check = checkWidget(toolkit, "Check mail")
    W.click(check.button)
    W.advance(0)
    T.eq(errors, {})
    local saved = FrameCraftDB.panels.p1.state
    T.eq(type(saved.components), "table", "the renderer wrote nested state into the saved table")
    T.ok(next(saved.components) ~= nil)
    T.eq(check.button.checked, true)
    T.eq(check.mark.shown, true)

    -- /reload: the saved table goes through validation, a new view is built on it
    Addon.Persistence.load()
    local reloaded = Addon.Persistence.panel("p1").state
    T.eq(reloaded, saved, "nested state passed validation unchanged")
    local view2, toolkit2 = setup(reloaded)
    view2:setTree(gathering(false), true)
    W.advance(0)
    T.eq(checkWidget(toolkit2, "Check mail").button.checked, true)
    T.eq(checkWidget(toolkit2, "Check mail").mark.shown, true)
    T.eq(checkWidget(toolkit2, "Visit trainer").button.checked, false)
    -- and unticking is saved too
    W.click(checkWidget(toolkit2, "Check mail").button)
    W.advance(0)
    Addon.Persistence.load()
    local view3, toolkit3 = setup(Addon.Persistence.panel("p1").state)
    view3:setTree(gathering(false), true)
    W.advance(0)
    T.eq(checkWidget(toolkit3, "Check mail").button.checked, false)
end)

T.test("removed nodes release their widgets to the pool and added nodes reuse them", function()
    local view, toolkit = setup()
    view:setTree(gathering(true), false)
    W.advance(0)
    local withStone = toolkit.liveWidgets
    local stoneBar = barUnder(toolkit, "0 / 20")
    local built = toolkit.built.bar + toolkit.built.text + toolkit.built.check

    view:setTree(gathering(false), false)
    W.advance(0)
    T.eq(toolkit.liveWidgets, withStone - 3, "label, count and bar of the removed tracker")
    T.eq(stoneBar.released, true)
    T.eq(W.scriptCount(stoneBar.frame), 0)
    T.eq(#stoneBar.frame.points, 0)

    view:setTree(gathering(true), false)
    W.advance(0)
    T.eq(toolkit.liveWidgets, withStone)
    T.eq(toolkit.built.bar + toolkit.built.text + toolkit.built.check, built, "nothing new was built")
    T.ok(barUnder(toolkit, "0 / 20") == stoneBar, "the pooled bar came back")
end)

T.test("destroying the view returns everything and stops listening to the game", function()
    local view, toolkit, data = setup()
    view:setTree(gathering(true), true)
    W.advance(0)
    T.ok(toolkit.liveWidgets > 10)
    T.ok(next(data.subs) ~= nil)
    view:destroy()
    T.eq(toolkit.liveWidgets, 0)
    T.eq(toolkit:getRoot("p1"), nil)
    T.eq(next(data.subs), nil)
    T.eq(W.fire("PLAYER_MONEY"), 0)
    T.eq(W.fire("BAG_UPDATE_DELAYED"), 0)
    T.eq(W.fire("GET_ITEM_INFO_RECEIVED", 3858, true), 0)
end)

-- end to end through Main.lua -------------------------------------------------------------

local function boot(generated)
    for i = 1, #views do views[i].view:destroy() views[i].data:destroy() end
    views = {}
    Addon.stop()
    Addon.clearDiagnostics()
    W.reset()
    FrameCraftDB = nil
    ns.generated = generated
    W.fire("ADDON_LOADED", "FrameCraft")
    W.fire("PLAYER_LOGIN")
    W.fire("PLAYER_ENTERING_WORLD")
    W.advance(0.5)
    return Addon.state
end

local BUNDLED = ns.generated       -- addon/FrameCraft/Generated.lua, loaded by the header

local function runtimeReady()
    return type(ns.OpenUI) == "table" and type(ns.OpenUI.new) == "function"
        and type(FC.Renderer) == "table"
end

T.test("the bundled Generated.lua loads through Main.lua with whatever runtime is in the tree", function()
    local state = boot(BUNDLED)
    T.eq(#state.entries, 1)
    T.eq(state.revision, "bundled-example-1")
    T.eq(W.errors, {}, "no Lua error on the way")
    local shown = 0
    for _, root in pairs(Addon.toolkit.roots) do
        if W.isVisible(root.frame) then shown = shown + 1 end
    end
    T.eq(shown, 1, "exactly one window: the panel, or the diagnostic panel")
    if runtimeReady() then
        T.eq(state.rendered, 1, table.concat(Addon.statusLines(), " / "))
        local root = Addon.toolkit:getRoot(BUNDLED.panels[1].id)
        T.eq(root.titleText.text, "Gathering dashboard")
        T.eq(root.content.width, 320)
        T.ok(Addon.toolkit.liveWidgets >= 15)
        T.eq(Addon.toolkit:getRoot(Addon.DIAGNOSTIC_PANEL_ID), nil)
    else
        T.ok(Addon.toolkit:getRoot(Addon.DIAGNOSTIC_PANEL_ID), "fallback panel")
    end
    Addon.stop()
end)

T.test("an invalid definition next to a valid one does not stop the valid one", function()
    if not runtimeReady() then return end                  -- covered with a fake in test_main.lua
    local state = boot({
        schemaVersion = 1, libraryVersion = BUNDLED.libraryVersion, revision = "mixed",
        panels = {
            { id = "broken", title = "Broken", source = "x = 1\n" },
            { id = "nonsense", title = "Nonsense", source = "this is not openui lang (((" },
            BUNDLED.panels[1],
        },
    })
    T.eq(state.entries[1].status, "failed")
    T.eq(state.entries[2].status, "failed")
    T.eq(state.entries[3].status, "rendered", table.concat(Addon.statusLines(), " / "))
    T.eq(Addon.toolkit:getRoot("broken"), nil)
    T.eq(Addon.toolkit:getRoot("nonsense"), nil)
    T.ok(Addon.toolkit:getRoot(BUNDLED.panels[1].id))
    T.eq(W.errors, {}, "bad definitions are data problems, not Lua errors")
    Addon.stop()
end)

T.test("a definition with problems that still has a root is drawn and flagged in the status", function()
    if not runtimeReady() then return end
    local state = boot({
        schemaVersion = 1, libraryVersion = BUNDLED.libraryVersion, revision = "partial",
        panels = {
            { id = "cut", title = "Cut off", source = "root = Panel(\"Cut off\", [note, " },
            { id = "odd", title = "Odd", source = "root = Panel(\"Odd\", [a, b])\na = Foo(1)\nb = Text(\"kept\")\n" },
        },
    })
    T.eq(W.errors, {})
    local lines = table.concat(Addon.statusLines(), " / ")
    T.eq(state.entries[2].status, "rendered", lines)
    T.ok((state.entries[2].errors or 0) >= 1, lines)
    T.ok(string.find(lines, "2. Odd: shown, unlocked, 1 errors", 1, true), lines)
    if state.entries[1].status == "rendered" then
        T.ok(string.find(lines, "incomplete definition", 1, true), lines)
    end
    Addon.stop()
end)
