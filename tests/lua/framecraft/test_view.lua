-- groups: library,framecraft,testing
-- The view against hand-built trees, so these tests do not need the OpenUI runtime.
local _, ns, T = ...
local FC = ns.FrameCraft
local MockToolkit, MockData = ns.Testing.MockToolkit, ns.Testing.MockData

local function node(kind, path, props, statementId)
    return { type = kind, path = path, props = props or {}, statementId = statementId }
end

local function gathering(extra)
    local materials = {
        node("Text", "root/c3/c1", { content = "Materials", size = 16, color = "gold" }, "heading"),
        node("ItemTracker", "root/c3/c2", { itemId = 3858, goal = 50 }, "ore"),
    }
    if extra then materials[#materials + 1] = extra end
    return node("Panel", "root", {
        title = "Gathering dashboard",
        width = 320,
        children = {
            node("Row", "root/c1", { children = {
                node("GoldBalance", "root/c1/c1", { label = "Gold" }, "gold"),
                node("BagCapacity", "root/c1/c2", { label = "Bags" }, "bags"),
            } }, "overview"),
            node("Column", "root/c3", { children = materials }, "materials"),
            node("Checklist", "root/c4", { title = "Tonight", items = { "Visit trainer", "Check mail" } }, "goals"),
        },
    }, "root")
end

local function setup(values, store)
    local toolkit = MockToolkit.new()
    local data = MockData.new(values or {
        money = 1234567,
        bags = { used = 40, total = 80 },
        items = { [3858] = { count = 12, name = "Mithril Ore" } },
    })
    local errors = {}
    local view = FC.View.new({
        toolkit = toolkit, data = data, store = store or {}, panelId = "p1", title = "Fallback",
        onError = function(message) errors[#errors + 1] = message end,
    })
    return view, toolkit, data, errors
end

T.test("nothing is drawn until a frame runs, then the whole tree appears", function()
    local view, toolkit, _, errors = setup()
    view:setTree(gathering(), true)
    T.eq(toolkit:count(), 0)
    T.eq(toolkit:frame(), 1)
    T.eq(errors, {})
    T.eq(#toolkit.roots, 1)
    T.eq(toolkit.roots[1].props.title, "Gathering dashboard")
    T.eq(toolkit.roots[1].width, 320)
    T.ok(toolkit.roots[1].height > 100)
    T.eq(toolkit.widgets["root/c1/c1#value"].props.text, "123g 45s 67c")
    T.eq(toolkit.widgets["root/c1/c2#count"].props.text, "40 / 80")
    T.eq(toolkit.widgets["root/c1/c2#bar"].props.value, 40)
    T.eq(toolkit.widgets["root/c3/c2#label"].props.text, "Mithril Ore")
    T.eq(toolkit.widgets["root/c3/c2#count"].props.text, "12 / 50")
    T.eq(toolkit.widgets["root/c4#item:2"].props.checked, false)
end)

T.test("row children sit side by side, columns stack downward", function()
    local view, toolkit = setup()
    view:setTree(gathering(), true)
    toolkit:frame()
    local gold, bags = toolkit.widgets["root/c1/c1#label"], toolkit.widgets["root/c1/c2#label"]
    T.eq(gold.y, bags.y)
    T.ok(bags.x > gold.x + 100, "second cell starts to the right")
    local heading, ore = toolkit.widgets["root/c3/c1#text"], toolkit.widgets["root/c3/c2#label"]
    T.eq(heading.x, ore.x)
    T.ok(ore.y >= heading.y + heading.h, "ore is below the heading")
    T.ok(heading.y > gold.y, "second panel child is below the first")
    for _, key in ipairs(toolkit:keys()) do
        local w = toolkit.widgets[key]
        T.ok(w.x >= 0 and w.x + w.w <= 320, key .. " stays inside the panel width")
        T.ok(w.y >= 0 and w.y + w.h <= toolkit.roots[1].height, key .. " stays inside the panel height")
    end
end)

T.test("many invalidations collapse into one flush", function()
    local view, toolkit = setup()
    view:setTree(gathering(), false)
    view:invalidate()
    view:invalidate()
    T.eq(#toolkit.queue, 1)
    toolkit:frame()
    T.eq(#toolkit.queue, 0)
end)

T.test("repainting the same tree touches no widget", function()
    local view, toolkit = setup()
    view:setTree(gathering(), true)
    toolkit:frame()
    toolkit:clearLog()
    view:setTree(gathering(), true)
    toolkit:frame()
    T.eq(toolkit.log, {})
end)

T.test("a node arriving later keeps every existing widget (no recreate, no move)", function()
    local view, toolkit = setup()
    view:setTree(gathering(), false)
    toolkit:frame()
    local before, created = {}, toolkit.created
    for key, widget in pairs(toolkit.widgets) do before[key] = widget end
    toolkit:clearLog()
    view:setTree(gathering(node("ItemTracker", "root/c3/c3", { itemId = 7912, goal = 20 }, "stone")), false)
    toolkit:frame()
    T.eq(toolkit.released, 0)
    T.eq(toolkit.created, created + 3)
    for key, widget in pairs(before) do
        T.ok(toolkit.widgets[key] == widget, key .. " is the same widget object")
    end
    T.eq(toolkit.widgets["root/c3/c3#label"].props.text, "Item 7912")
    T.eq(toolkit.widgets["root/c3/c3#count"].props.text, "--")
    -- widgets above the insertion point were not touched at all
    for i = 1, #toolkit.log do
        local key = toolkit.log[i].key
        T.ok(not string.find(key, "root/c1", 1, true), "untouched: " .. key)
    end
end)

T.test("removed nodes release their widgets and subscriptions", function()
    local view, toolkit, data = setup()
    view:setTree(gathering(), true)
    toolkit:frame()
    T.eq(data.active, 3)
    view:setTree(node("Panel", "root", { title = "Empty", children = {} }, "root"), true)
    toolkit:frame()
    T.eq(toolkit:count(), 0)
    T.eq(data.active, 0)
    T.eq(toolkit.roots[1].props.title, "Empty")
end)

T.test("game values update in place when the data source changes", function()
    local view, toolkit, data = setup()
    view:setTree(gathering(), true)
    toolkit:frame()
    local bar = toolkit.widgets["root/c1/c2#bar"]
    toolkit:clearLog()
    data:set("bags", nil, { used = 78, total = 80 })
    data:set("money", nil, 99)
    T.eq(#toolkit.queue, 1)
    toolkit:frame()
    T.ok(toolkit.widgets["root/c1/c2#bar"] == bar)
    T.eq(bar.props.value, 78)
    T.eq(toolkit.widgets["root/c1/c2#count"].props.text, "78 / 80")
    T.eq(toolkit.widgets["root/c1/c1#value"].props.text, "99c")
    T.eq(toolkit:ops("create"), 0)
    T.eq(toolkit:ops("release"), 0)
end)

T.test("unknown game values show as unknown, never as zero", function()
    local view, toolkit = setup({})
    view:setTree(gathering(), true)
    toolkit:frame()
    T.eq(toolkit.widgets["root/c1/c1#value"].props.text, "--")
    T.eq(toolkit.widgets["root/c1/c2#count"].props.text, "--")
    T.eq(toolkit.widgets["root/c1/c2#bar"].props.value, 0)
    T.eq(toolkit.widgets["root/c3/c2#label"].props.text, "Item 3858")
end)

T.test("checklist ticks are stored by statement name and survive a new view", function()
    local store = {}
    local view, toolkit = setup(nil, store)
    view:setTree(gathering(), true)
    toolkit:frame()
    toolkit:fire("root/c4#item:2", "toggle", true)
    toolkit:frame()
    T.eq(toolkit.widgets["root/c4#item:2"].props.checked, true)
    T.eq(store.components.goals.checked, { ["Check mail"] = true })
    view:destroy()
    T.eq(toolkit:count(), 0)
    T.eq(toolkit.roots[1].alive, false)

    local view2, toolkit2 = setup(nil, store)
    view2:setTree(gathering(), true)
    toolkit2:frame()
    T.eq(toolkit2.widgets["root/c4#item:2"].props.checked, true)
    T.eq(toolkit2.widgets["root/c4#item:1"].props.checked, false)
    toolkit2:fire("root/c4#item:2", "toggle", false)
    toolkit2:frame()
    T.eq(store.components.goals.checked, {})
end)

T.test("ticks of removed items are pruned only when the program is finished", function()
    local store = { components = { goals = { checked = { ["Old item"] = true, ["Check mail"] = true } },
        gone = { checked = { x = true } } } }
    local view, toolkit = setup(nil, store)
    view:setTree(gathering(), false)
    toolkit:frame()
    T.eq(store.components.goals.checked["Old item"], true)
    T.ok(store.components.gone ~= nil)
    view:setTree(gathering(), true)
    toolkit:frame()
    T.eq(store.components.goals.checked, { ["Check mail"] = true })
    T.eq(store.components.gone, nil)
end)

T.test("a statement used twice gets two independent widget sets", function()
    local view, toolkit = setup()
    view:setTree(node("Panel", "root", { title = "Twice", children = {
        node("GoldBalance", "root/c1", {}, "gold"),
        node("GoldBalance", "root/c2", {}, "gold"),
    } }, "root"), true)
    toolkit:frame()
    T.ok(toolkit.widgets["root/c1#value"] ~= toolkit.widgets["root/c2#value"])
    T.ok(toolkit.widgets["root/c2#value"].y > toolkit.widgets["root/c1#value"].y)
    T.eq(toolkit.widgets["root/c1#label"].props.text, "Gold")
end)

T.test("a changed component type at the same path replaces the widgets", function()
    local view, toolkit = setup()
    view:setTree(node("Panel", "root", { title = "A", children = { node("Text", "root/c1", { content = "hi" }) } }), false)
    toolkit:frame()
    view:setTree(node("Panel", "root", { title = "A", children = { node("GoldBalance", "root/c1", {}) } }), false)
    toolkit:frame()
    T.eq(toolkit.widgets["root/c1#text"], nil)
    T.ok(toolkit.widgets["root/c1#value"] ~= nil)
    T.eq(toolkit.released, 1)
end)

T.test("stray values, nulls and unknown components do not break the render", function()
    local view, toolkit, _, errors = setup()
    view:setTree(node("Panel", "root", { title = "Odd", width = 9999, children = {
        "a string", 42, false, {},
        node("Sparkline", "root/c5", {}),
        node("Text", "root/c6", { content = "still here", size = 500, color = "not-a-colour" }),
        node("ProgressBar", "root/c7", { label = "Half", value = 5, maximum = 0 }),
        node("Row", "root/c8", { children = {} }),
        node("Checklist", "root/c9", { title = "Dups", items = { "a", "a", 7 } }),
    } }), true)
    toolkit:frame()
    T.eq(errors, {})
    T.eq(toolkit.roots[1].width, 600)
    T.eq(toolkit.widgets["root/c6#text"].props.size, 32)
    T.eq(toolkit.widgets["root/c6#text"].props.color, FC.Theme.text)
    T.eq(toolkit.widgets["root/c7#count"].props.text, "--")
    T.ok(string.find(toolkit.widgets["root/c5#text"].props.text, "Sparkline", 1, true))
    T.eq(toolkit.widgets["root/c9#item:1"].props.label, "a")
    T.eq(toolkit.widgets["root/c9#item:2"].props.label, "a")
    T.eq(toolkit.widgets["root/c9#item:3"], nil)
    toolkit:fire("root/c9#item:2", "toggle", true)
    toolkit:frame()
    T.eq(toolkit.widgets["root/c9#item:1"].props.checked, false)
    T.eq(toolkit.widgets["root/c9#item:2"].props.checked, true)
end)

T.test("a non-Panel entry still gets a window with the fallback title", function()
    local view, toolkit = setup()
    view:setTree(node("Text", "root", { content = "just text" }), true)
    toolkit:frame()
    T.eq(toolkit.roots[1].props.title, "Fallback")
    T.eq(toolkit.widgets["root#text"].props.text, "just text")
end)

T.test("a nil tree keeps the last good render", function()
    local view, toolkit = setup()
    view:setTree(gathering(), false)
    toolkit:frame()
    local count = toolkit:count()
    view:setTree(nil, true)
    toolkit:frame()
    T.eq(toolkit:count(), count)
end)

T.test("a painting error is contained and reported", function()
    local view, toolkit, _, errors = setup()
    view:setTree(gathering(), false)
    toolkit:frame()
    local count = toolkit:count()
    local original = FC.Components.Text.measure
    FC.Components.Text.measure = function() error("boom") end
    view:setTree(gathering(), false)
    toolkit:frame()
    FC.Components.Text.measure = original
    T.eq(#errors, 1)
    T.ok(string.find(errors[1], "boom", 1, true))
    T.eq(toolkit:count(), count)
end)

T.test("colours and number formatting", function()
    local r, g, b, a = FC.Colors.parse("#ffd100")
    T.eq({ r, g, a }, { 1, 0.82 > 0 and g, 1 })
    T.ok(b == 0)
    T.ok(FC.Colors.isValid("GOLD"))
    T.ok(FC.Colors.isValid("#abc"))
    T.ok(FC.Colors.isValid("#11223344"))
    T.ok(not FC.Colors.isValid("#12"))
    T.ok(not FC.Colors.isValid("javascript:alert(1)"))
    T.ok(not FC.Colors.isValid(12))
    T.eq(FC.Util.int(1234567), "1,234,567")
    T.eq(FC.Util.int(999), "999")
    T.eq(FC.Util.int(1000), "1,000")
    T.eq(FC.Util.int(-1500), "-1,500")
    T.eq(FC.Util.int(12.0), "12")
    T.eq(FC.Util.money(0), "0c")
    T.eq(FC.Util.money(10000), "1g 0s 0c")
    T.eq(FC.Util.money(123456789), "12,345g 67s 89c")
    T.eq(FC.Util.money(nil), nil)
    T.eq(ns.FrameCraftLibrary.formats.color("red"), true)
end)
