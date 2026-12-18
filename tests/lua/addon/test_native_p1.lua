-- groups: openui,library,framecraft
-- load: tests/lua/addon/wow_stubs.lua, addon/FrameCraft/files.txt
-- Library 2.3.0 in the native toolkit: the slider widget (a drag reports one "change" when the
-- mouse comes up, never for the toolkit's own SetValue) and portraits on icon widgets.
local _, ns, T = ...
local W = WowStubs
local FC = ns.FrameCraft
local Addon = FC.Addon
local Toolkit = Addon.NativeToolkit

local function setup()
    W.reset()
    local errors = {}
    local toolkit = Toolkit.new({
        onError = function(where, err) errors[#errors + 1] = where .. ": " .. tostring(err) end,
        readTimer = Addon.Timers.read,
        readUnit = Addon.Timers.readUnit,
    })
    local root = toolkit:createRoot("p")
    toolkit:setRootSize(root, 200, 100)
    return toolkit, root, errors
end

local function sliderWidget(toolkit, root, props)
    local widget = toolkit:create(root, "slider", "s#slider")
    toolkit:setProps(widget, props or { value = 50, min = 10, max = 200, step = 10 })
    toolkit:setRect(widget, 0, 0, 180, 16)
    return widget
end

T.test("the slider shows the value it is given and reports a drag once, on release", function()
    local toolkit, root, errors = setup()
    local widget = sliderWidget(toolkit, root)
    local seen = {}
    toolkit:on(widget, "change", function(value) seen[#seen + 1] = value end)
    local slider = widget.slider
    T.eq({ slider:GetMinMaxValues() }, { 10, 200 })
    T.eq(slider:GetValue(), 50)
    T.eq(slider.step, 10)
    T.eq(slider.obeyStep, true)
    T.eq(seen, {}, "the toolkit's own SetValue is not a change")
    W.slide(slider, 80, false)
    W.slide(slider, 120, false)
    T.eq(seen, {}, "nothing while dragging")
    -- A repaint mid-drag does not move the thumb back.
    toolkit:setProps(widget, { value = 50, min = 10, max = 200, step = 10 })
    T.eq(slider:GetValue(), 120)
    W.mouseUp(slider)
    T.eq(seen, { 120 })
    W.mouseUp(slider)
    T.eq(seen, { 120 }, "a click with no move reports nothing")
    toolkit:setProps(widget, { value = 120, min = 10, max = 200, step = 10 })
    T.eq(seen, { 120 })
    T.eq(errors, {})
end)

T.test("a released slider never calls a stale handler", function()
    local toolkit, root, errors = setup()
    local widget = sliderWidget(toolkit, root)
    local calls = 0
    toolkit:on(widget, "change", function() calls = calls + 1 end)
    toolkit:release(widget)
    local again = sliderWidget(toolkit, root, { value = 1, min = 0, max = 5 })
    T.ok(again == widget, "pooled")
    W.slide(again.slider, 4)
    T.eq(calls, 0)
    T.eq(again.slider.step, 0.05, "no step: a hundredth of the range")
    T.eq(again.slider.obeyStep, false)
    T.eq(errors, {})
end)

T.test("a portrait icon draws the unit's portrait and refreshes it", function()
    local toolkit, root, errors = setup()
    local widget = toolkit:create(root, "icon", "p#portrait")
    toolkit:setProps(widget, { portrait = "party1", size = 48 })
    T.eq(widget.texture.portrait, "party1")
    local before = widget.texture.portraitCount
    W.advance(2.5)
    T.ok(widget.texture.portraitCount > before, "redrawn by the ticker")
    toolkit:setProps(widget, { portrait = "boss1" })
    T.eq(widget.texture.portrait, "player", "an unlisted unit falls back to the player")
    -- Turned back into a normal icon, and released: the portrait stops refreshing.
    toolkit:setProps(widget, { texture = 135232 })
    T.eq(widget.texture.texture, 135232)
    local count = widget.texture.portraitCount
    W.advance(5)
    T.eq(widget.texture.portraitCount, count)
    T.eq(errors, {})
end)

T.test("a whole program with a Slider, Tabs, Grid and portrait renders in the game", function()
    local toolkit, _, errors = setup()
    local store = {}
    local renderer = FC.Renderer.new({
        panelId = "p1", title = "T", toolkit = toolkit, store = store,
        onError = function(message) errors[#errors + 1] = message end,
    })
    renderer:setSource(table.concat({
        'root = Panel("All", [top, pages])',
        'top = Row([face, pick])',
        'face = CharacterPortrait("player", 48)',
        '$goal = 20',
        'pick = Slider("Goal", $goal, 0, 100, 5)',
        'pages = Tabs(["Bar", "Grid"], [bar, grid])',
        'bar = ProgressBar("Ore", 10, $goal)',
        'grid = Grid([Text("a"), Text("b")], 2)',
    }, "\n"))
    renderer:flush()
    T.eq(errors, {})
    local slider, bar
    for _, root in pairs(toolkit.roots) do
        for widget in pairs(root.widgets) do
            if widget.kind == "slider" then slider = widget end
            if widget.kind == "bar" then bar = widget end
        end
    end
    T.ok(slider and bar, "slider and bar drawn")
    T.eq(select(2, bar.frame:GetMinMaxValues()), 20)
    W.slide(slider.slider, 65)
    renderer:flush()
    T.eq(store.state["$goal"], 65)
    T.eq(select(2, bar.frame:GetMinMaxValues()), 65)
    T.eq(errors, {})
end)

T.test("clicking a tab name in the game switches the page; a pooled text is not clickable", function()
    local toolkit, _, errors = setup()
    local store = {}
    local renderer = FC.Renderer.new({
        panelId = "p1", title = "T", toolkit = toolkit, store = store,
        onError = function(message) errors[#errors + 1] = message end,
    })
    renderer:setSource(table.concat({
        'root = Panel("Book", [pages])',
        'pages = Tabs(["One", "Two"], [Text("first page"), Text("second page")])',
    }, "\n"))
    renderer:flush()
    local function find(text)
        for widget in pairs(toolkit:getRoot("p1").widgets) do
            if widget.kind == "text" and widget.fontString.text == text then return widget end
        end
    end
    T.ok(find("first page") and not find("second page"))
    local two = find("Two")
    T.ok(W.mouseUp(two.frame), "the tab name takes the click")
    W.advance(0)
    T.ok(find("second page") and not find("first page"))
    T.eq(store.components.pages.selected, 2)
    -- Drop the tabs: their text widgets go back to the pool without the click script.
    renderer:setSource('root = Panel("Book", [Text("plain")])')
    renderer:flush()
    T.ok(#toolkit.pools.text > 0, "released texts are pooled")
    for _, widget in ipairs(toolkit.pools.text) do
        T.eq(widget.frame:IsMouseEnabled(), false)
        T.eq(widget.frame.scripts.OnMouseUp, nil)
    end
    T.eq(errors, {})
end)

T.test("an icon with a timer key gets the client's swipe and countdown, also in combat", function()
    local toolkit, root, errors = setup()
    local widget = toolkit:create(root, "icon", "b#icon")
    toolkit:setProps(widget, { texture = 135906, size = 32, timer = "aura:player:19838" })
    local cooldown = widget.cooldown
    T.ok(W.isVisible(cooldown) or cooldown.shown, "the swipe is shown")
    T.ok(W.isDuration(cooldown.cooldown.duration), "the aura's own duration object")
    T.eq({ cooldown.reverse, cooldown.hideNumbers, widget.timerStatus }, { true, false, "native" })
    -- An aura without a duration, or one that is gone, shows the plain icon.
    toolkit:setProps(widget, { texture = 135893, size = 32, timer = "aura:player:465" })
    T.eq({ cooldown.cooldown, cooldown.shown }, { nil, false })
    toolkit:setProps(widget, { texture = 135906, size = 32, timer = "aura:player:1" })
    T.eq({ cooldown.cooldown, widget.timerStatus }, { nil, "unknown" })
    -- In combat the times are secret; the duration object still reaches the swipe.
    W.combat = true
    toolkit:setProps(widget, { texture = 135906, size = 32, timer = "aura:player:19838" })
    W.advance(0.5)
    T.ok(W.isDuration(cooldown.cooldown.duration))
    T.eq(errors, {})
end)

T.test("a pooled icon loses its countdown when another component reuses it", function()
    local toolkit, root, errors = setup()
    local widget = toolkit:create(root, "icon", "b#icon")
    toolkit:setProps(widget, { texture = 135906, timer = "aura:player:19838" })
    local cooldown = widget.cooldown
    toolkit:release(widget)
    T.eq({ cooldown.cooldown, cooldown.shown, toolkit:timerReport("icon").total }, { nil, false, 0 })
    local again = toolkit:create(root, "icon", "g#icon")
    T.ok(again.cooldown == cooldown, "the same pooled icon")
    toolkit:setProps(again, { texture = 135232 })
    W.advance(1)
    T.eq({ cooldown.cooldown, cooldown.shown, again.timerKey }, { nil, false, nil })
    -- Dropping the key from a live icon stops it too.
    toolkit:setProps(again, { texture = 135906, timer = "aura:player:19838" })
    T.ok(cooldown.cooldown ~= nil)
    toolkit:setProps(again, { texture = 135906 })
    T.eq({ cooldown.cooldown, toolkit:timerReport("icon").total }, { nil, 0 })
    T.eq(errors, {})
end)
