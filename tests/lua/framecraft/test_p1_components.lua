-- groups: openui,library,framecraft,testing
-- Grid, Tabs, Icon, CharacterPortrait and Slider (library 2.3.0) through the renderer.
local _, ns, T = ...
local FC = ns.FrameCraft
local MockToolkit, MockData = ns.Testing.MockToolkit, ns.Testing.MockData

local function setup(store, queries)
    local toolkit = MockToolkit.new()
    local data = MockData.new({})
    data.queries = queries or {}
    local errors, last = {}, nil
    local panel = FC.Renderer.new({
        panelId = "p1", title = "Preview", toolkit = toolkit, data = data, store = store or {},
        onError = function(message) errors[#errors + 1] = message end,
        onDiagnostics = function(result) last = result end,
    })
    return panel, toolkit, errors, function() return last end
end

local function render(source, store, queries)
    local panel, toolkit, errors, last = setup(store, queries)
    local result = panel:setSource(source)
    toolkit:frame()
    toolkit:frame()
    T.eq(errors, {})
    return panel, toolkit, result, last
end

local function widgetsOf(toolkit, kind)
    local out = {}
    for key, w in pairs(toolkit.widgets) do
        if w.kind == kind then out[#out + 1] = w end
    end
    table.sort(out, function(a, b)
        if a.y ~= b.y then return a.y < b.y end
        return a.x < b.x
    end)
    return out
end

local function texts(toolkit)
    local out = {}
    for _, w in ipairs(widgetsOf(toolkit, "text")) do out[#out + 1] = w.props.text end
    return out
end

local function textWidget(toolkit, text)
    for _, w in pairs(toolkit.widgets) do
        if w.kind == "text" and w.props.text == text then return w end
    end
    return nil
end

T.test("Grid places children in rows of equal cells", function()
    local _, toolkit, result = render(table.concat({
        'root = Panel("Bags", [g], 300)',
        'g = Grid([Text("a"), Text("b"), Text("c"), Text("d"), Text("e")], 2)',
    }, "\n"))
    T.eq(result.errors, {})
    local list = widgetsOf(toolkit, "text")
    T.eq(#list, 5)
    T.eq(list[1].x, list[3].x)
    T.eq(list[1].y, list[2].y)
    T.ok(list[3].y > list[1].y)
    T.ok(list[2].x > list[1].x)
    T.ok(list[1].w < 150)
end)

T.test("Grid of Icons from a query row", function()
    local _, toolkit, result = render(table.concat({
        'root = Panel("Items", [g])',
        'g = Grid(@Each(items.rows, "i", Icon(i.icon, 32, i.name)), 4)',
        'items = Query("items", {itemIds: [1, 2]}, {rows: []})',
    }, "\n"), nil, { items = { rows = {
        { name = "Ore", icon = 135232 }, { name = "Stone", icon = 135246 } } } })
    T.eq(result.errors, {})
    local icons = widgetsOf(toolkit, "icon")
    T.eq(#icons, 2)
    T.eq(icons[1].props.texture, 135232)
    T.eq(icons[1].w, 32)
    T.eq(texts(toolkit), { "Ore", "Stone" })
end)

T.test("CharacterPortrait asks the toolkit for the unit's portrait", function()
    local _, toolkit, result = render('root = Panel("Me", [p])\np = CharacterPortrait("party1", 48)')
    T.eq(result.errors, {})
    local icons = widgetsOf(toolkit, "icon")
    T.eq(#icons, 1)
    T.eq(icons[1].props.portrait, "party1")
    T.eq(icons[1].w, 48)
    local _, toolkit2 = render('root = Panel("Me", [p])\np = CharacterPortrait()')
    T.eq(widgetsOf(toolkit2, "icon")[1].props.portrait, "player")
end)

local TABS = table.concat({
    'root = Panel("Book", [pages])',
    'pages = Tabs(["One", "Two"], [first, second])',
    'first = Column([Text("first page")])',
    'second = Column([goals])',
    'goals = Checklist("Todo", ["a", "b"])',
}, "\n")

T.test("Tabs show only the chosen page and remember the choice", function()
    local store = {}
    local panel, toolkit, result = render(TABS, store)
    T.eq(result.errors, {})
    T.ok(textWidget(toolkit, "first page") ~= nil)
    T.eq(#widgetsOf(toolkit, "check"), 0)
    local one, two = textWidget(toolkit, "One"), textWidget(toolkit, "Two")
    T.eq(one.props.color, FC.Theme.heading)
    T.eq(two.props.color, FC.Theme.muted)
    toolkit:fire(two.key, "click")
    toolkit:frame()
    T.eq(textWidget(toolkit, "first page"), nil)
    T.eq(#widgetsOf(toolkit, "check"), 2)
    -- Tick one box on page two, go back to page one: the tick is kept while hidden.
    toolkit:fire(widgetsOf(toolkit, "check")[1].key, "toggle", true)
    toolkit:frame()
    toolkit:fire(textWidget(toolkit, "One").key, "click")
    toolkit:frame()
    T.eq(#widgetsOf(toolkit, "check"), 0)
    T.ok(store.components.goals ~= nil and store.components.goals.checked.a == true)
    panel:destroy()
    -- A new panel from the same store opens on the saved tab.
    local _, toolkit2 = render(TABS, store)
    T.ok(textWidget(toolkit2, "first page") ~= nil)
    toolkit2:fire(textWidget(toolkit2, "Two").key, "click")
    toolkit2:frame()
    local _, toolkit3 = render(TABS, store)
    T.eq(widgetsOf(toolkit3, "check")[1].props.checked, true)
end)

T.test("Tabs with fewer pages than names, or an out of range choice, still draw", function()
    local store = { components = { pages = { selected = 9 } } }
    local _, toolkit, result = render(table.concat({
        'root = Panel("Book", [pages])',
        'pages = Tabs(["One", "Two", "Three"], [Text("only")])',
    }, "\n"), store)
    T.eq(result.errors, {})
    T.ok(textWidget(toolkit, "only") ~= nil)
    T.eq(textWidget(toolkit, "Two"), nil)
end)

local SLIDER = table.concat({
    'root = Panel("Goals", [pick, bar])',
    '$goal = 50',
    'pick = Slider("Goal", $goal, 10, 200, 10)',
    'bar = ProgressBar("Ore", 20, $goal)',
}, "\n")

T.test("a Slider writes its state variable and every reader updates", function()
    local store = {}
    local panel, toolkit, result = render(SLIDER, store)
    T.eq(result.errors, {})
    T.ok(FC.isDeployable(result))
    local slider = widgetsOf(toolkit, "slider")[1]
    T.eq({ slider.props.value, slider.props.min, slider.props.max, slider.props.step }, { 50, 10, 200, 10 })
    T.ok(textWidget(toolkit, "Goal: 50") ~= nil)
    local bar = widgetsOf(toolkit, "bar")[1]
    T.eq(bar.props.max, 50)
    toolkit:fire(slider.key, "change", 123)
    toolkit:frame()
    T.ok(textWidget(toolkit, "Goal: 120") ~= nil)
    T.eq(widgetsOf(toolkit, "bar")[1].props.max, 120)
    T.eq(widgetsOf(toolkit, "slider")[1].props.value, 120)
    T.eq(store.state["$goal"], 120)
    panel:destroy()
    -- The saved value wins over the declared default when the panel is drawn again.
    local _, toolkit2 = render(SLIDER, store)
    T.eq(widgetsOf(toolkit2, "slider")[1].props.value, 120)
    T.eq(widgetsOf(toolkit2, "bar")[1].props.max, 120)
end)

T.test("a Slider with a plain number keeps its position locally", function()
    local store = {}
    local _, toolkit = render('root = Panel("S", [s])\ns = Slider("Volume", 3, 0, 10)', store)
    local slider = widgetsOf(toolkit, "slider")[1]
    T.eq(slider.props.value, 3)
    toolkit:fire(slider.key, "change", 7.4)
    toolkit:frame()
    T.eq(widgetsOf(toolkit, "slider")[1].props.value, 7)
    T.ok(textWidget(toolkit, "Volume: 7") ~= nil)
    T.eq(store.components.s.value, 7)
end)

T.test("Slider ranges are sanitised", function()
    local _, toolkit = render('root = Panel("S", [s])\ns = Slider("Odd", 5, 10, 0, 0.5)')
    local slider = widgetsOf(toolkit, "slider")[1]
    T.eq({ slider.props.min, slider.props.max, slider.props.step, slider.props.value }, { 0, 10, 0.5, 5 })
    toolkit:fire(slider.key, "change", 2.3)
    toolkit:frame()
    T.ok(textWidget(toolkit, "Odd: 2.5") ~= nil)
end)

T.test("saved state variables the program no longer declares are forgotten", function()
    local store = { state = { ["$goal"] = 120, ["$old"] = 3 } }
    local _, toolkit = render(SLIDER, store)
    T.eq(widgetsOf(toolkit, "slider")[1].props.value, 120)
    T.eq(store.state, { ["$goal"] = 120 })
end)

T.test("a Slider label never ends in a bare decimal point", function()
    local _, toolkit = render('root = Panel("S", [s])\ns = Slider("Step", 0, 0, 10, 0.1)')
    toolkit:fire(widgetsOf(toolkit, "slider")[1].key, "change", 7.000000000000001)
    toolkit:frame()
    T.ok(textWidget(toolkit, "Step: 7") ~= nil)
    toolkit:fire(widgetsOf(toolkit, "slider")[1].key, "change", 6.3)
    toolkit:frame()
    T.ok(textWidget(toolkit, "Step: 6.3") ~= nil)
end)

T.test("an Icon whose row has no icon yet still draws (a question mark)", function()
    local _, toolkit, result, last = render(table.concat({
        'root = Panel("Items", [g])',
        'g = Grid(@Each(items.rows, "i", Icon(i.icon, 32, i.name)), 4)',
        'items = Query("items", {itemIds: [1]}, {rows: []})',
    }, "\n"), nil, { items = { rows = { { name = "Uncached" } } } })
    T.eq(last().errors, {})
    T.eq(widgetsOf(toolkit, "icon")[1].props.texture, "question")
end)

T.test("a default off the step grid is shown as declared", function()
    local _, toolkit = render('root = Panel("S", [s, t])\n$goal = 50\ns = Slider("Target", $goal, 1, 200, 5)\nt = Text("Goal " + $goal)')
    T.ok(textWidget(toolkit, "Target: 50") ~= nil)
    T.eq(widgetsOf(toolkit, "slider")[1].props.value, 50)
    toolkit:fire(widgetsOf(toolkit, "slider")[1].key, "change", 50)
    toolkit:frame()
    T.ok(textWidget(toolkit, "Target: 51") ~= nil, "a drag lands on the grid")
    T.ok(textWidget(toolkit, "Goal 51") ~= nil)
end)
