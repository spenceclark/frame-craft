-- groups: openui,library,framecraft,testing
-- End to end inside Lua: OpenUI session -> renderer -> recording toolkit.
-- Covers the "Incremental UI" row of the docs/spec.md test table.
local _, ns, T = ...
local FC = ns.FrameCraft
local MockToolkit, MockData = ns.Testing.MockToolkit, ns.Testing.MockData

-- No guard on purpose: while the OpenUI runtime is missing this file must fail loudly.

-- examples/gathering.oui
local SOURCE = table.concat({
    'root = Panel("Gathering dashboard", [overview, materials, goals], 320)',
    'overview = Row([gold, bagSpace])',
    'gold = Text("Gold: " + @Money(money.copper), 12, "gold")',
    'bagSpace = ProgressBar("Bags", bags.used, bags.total)',
    'materials = Column([heading, tracked])',
    'heading = Text("Materials", 16)',
    'tracked = Column(@Each(items.rows, "i", ProgressBar(i.name, i.count, 50, i.count >= 50 ? "green" : "blue", i.icon)))',
    'goals = Checklist("Tonight", ["Visit trainer", "Gather materials", "Check mail"])',
    'money = Query("money", {}, {copper: 0})',
    'bags = Query("bags", {}, {used: 0, free: 0, total: 1, rows: []})',
    'items = Query("items", {itemIds: [3858, 7912]}, {rows: []})',
    '',
}, "\n")

local function setup(store)
    local toolkit = MockToolkit.new()
    local data = MockData.new({})
    data.queries = {
        money = { copper = 1234567 },
        bags = { used = 40, free = 40, total = 80, rows = {} },
        items = { rows = {
            { itemId = 3858, name = "Mithril Ore", icon = 135232, count = 12 },
            { itemId = 7912, name = "Solid Stone", icon = 135246, count = 3 },
        } },
    }
    local errors, last = {}, nil
    local panel = FC.Renderer.new({
        panelId = "p1", title = "Preview", toolkit = toolkit, data = data, store = store or {},
        onError = function(message) errors[#errors + 1] = message end,
        onDiagnostics = function(result) last = result end,
    })
    return panel, toolkit, data, errors, function() return last end
end

-- Everything a user would see: widget key -> kind, rect and props.
local function snapshot(toolkit)
    local out = { title = toolkit.roots[1] and toolkit.roots[1].props.title,
        width = toolkit.roots[1] and toolkit.roots[1].width, height = toolkit.roots[1] and toolkit.roots[1].height,
        widgets = {} }
    for key, w in pairs(toolkit.widgets) do
        out.widgets[key] = { kind = w.kind, x = w.x, y = w.y, w = w.w, h = w.h, props = w.props }
    end
    return out
end

local function batch()
    local panel, toolkit, _, errors = setup()
    local result = panel:setSource(SOURCE)
    toolkit:frame()
    T.eq(errors, {})
    return snapshot(toolkit), result, toolkit
end

T.test("a deployed source renders in one chunk plus finish", function()
    local shot, result, toolkit = batch()
    T.eq(result.errors, {})
    T.eq(result.unresolved, {})
    T.eq(result.finished, true)
    T.eq(shot.title, "Gathering dashboard")
    T.eq(shot.width, 320)
    local kinds = { text = 0, bar = 0, check = 0, icon = 0 }
    for _, w in pairs(shot.widgets) do kinds[w.kind] = kinds[w.kind] + 1 end
    -- gold: 1 text; bags: 2 text + 1 bar; ore, stone: 2 text + 1 bar + 1 icon each;
    -- heading: 1; checklist: title + 3 checks
    T.eq(kinds, { text = 9, bar = 3, check = 3, icon = 2 })
    T.eq(toolkit.released, 0)
    local gold
    for _, w in pairs(shot.widgets) do
        if w.kind == "text" and string.find(w.props.text, "^Gold") then gold = w.props.text end
    end
    T.eq(gold, "Gold: 123g 45s 67c")
end)

T.test("widgets appear before the stream finishes and are never recreated", function()
    local panel, toolkit, _, errors = setup()
    local firstWidgetAt, seen = nil, {}
    for i = 1, #SOURCE do
        panel:append(string.sub(SOURCE, i, i))
        toolkit:frame()
        if not firstWidgetAt and toolkit:count() > 0 then firstWidgetAt = i end
        for key, widget in pairs(toolkit.widgets) do
            if seen[key] == nil then seen[key] = widget end
            T.ok(seen[key] == widget, "widget object replaced for " .. key)
        end
    end
    T.ok(firstWidgetAt ~= nil and firstWidgetAt < #SOURCE * 0.6,
        "first widget should appear well before the end, got byte " .. tostring(firstWidgetAt))
    panel:finish()
    toolkit:frame()
    T.eq(errors, {})
    T.eq(#toolkit.roots, 1)
    T.eq(snapshot(toolkit), (batch()))
end)

T.test("the root window exists before the last chunk arrives", function()
    local panel, toolkit = setup()
    local half = math.floor(#SOURCE / 2)
    panel:append(string.sub(SOURCE, 1, half))
    toolkit:frame()
    T.eq(#toolkit.roots, 1)
    T.eq(toolkit.roots[1].props.title, "Gathering dashboard")
    T.ok(toolkit:count() > 0)
    panel:append(string.sub(SOURCE, half + 1))
    panel:finish()
    toolkit:frame()
    T.eq(snapshot(toolkit), (batch()))
end)

T.test("the final picture does not depend on how the stream was chunked", function()
    local expected = batch()
    local seed = 16001
    local function random(n) -- small LCG so the test is the same on every Lua version
        seed = (seed * 1103 + 12345) % 65536
        return seed % n + 1
    end
    for _ = 1, 12 do
        local panel, toolkit, _, errors = setup()
        local i = 1
        while i <= #SOURCE do
            local size = random(40)
            panel:append(string.sub(SOURCE, i, i + size - 1))
            if random(3) == 1 then toolkit:frame() end
            i = i + size
        end
        panel:finish()
        toolkit:frame()
        T.eq(errors, {})
        T.eq(snapshot(toolkit), expected)
    end
end)

T.test("several appends between frames cost one flush", function()
    local panel, toolkit = setup()
    for i = 1, #SOURCE, 7 do panel:append(string.sub(SOURCE, i, i + 6)) end
    T.eq(#toolkit.queue, 1)
    T.eq(toolkit:count(), 0)
    toolkit:frame()
    T.ok(toolkit:count() > 0)
end)

T.test("ticks survive a redeploy under the same statement name", function()
    local store = {}
    local panel, toolkit = setup(store)
    panel:setSource(SOURCE)
    toolkit:frame()
    local key
    for _, k in ipairs(toolkit:keys()) do
        if toolkit.widgets[k].kind == "check" and toolkit.widgets[k].props.label == "Check mail" then key = k end
    end
    T.ok(key, "checklist item widget exists")
    toolkit:fire(key, "toggle", true)
    toolkit:frame()
    panel:destroy()

    -- Redeployed definition: checklist moved to the top and one item renamed.
    local edited = table.concat({
        'root = Panel("Gathering v2", [goals, gold])',
        'goals = Checklist("Tonight", ["Check mail", "Sell junk"])',
        'gold = Text("Gold")',
        '',
    }, "\n")
    local panel2, toolkit2 = setup(store)
    panel2:setSource(edited)
    toolkit2:frame()
    local found
    for _, k in ipairs(toolkit2:keys()) do
        if toolkit2.widgets[k].kind == "check" and toolkit2.widgets[k].props.label == "Check mail" then
            found = toolkit2.widgets[k]
        end
    end
    T.ok(found, "checklist item exists after redeploy")
    T.eq(found.props.checked, true)
    T.eq(store.components.goals.checked, { ["Check mail"] = true })
end)

T.test("a broken program keeps the last good render and reports diagnostics", function()
    local panel, toolkit, _, errors, last = setup()
    panel:append('root = Panel("Half", [a, b])\na = Text("first")\n')
    toolkit:frame()
    local count = toolkit:count()
    T.ok(count > 0)
    panel:append('b = Nonsense(1, 2)\n')
    panel:finish()
    toolkit:frame()
    T.eq(errors, {})
    T.ok(toolkit:count() >= count, "the good part is still on screen")
    local result = last()
    T.ok(result ~= nil and #result.errors > 0, "the unknown component was reported")
end)

T.test("destroy releases every widget, subscription and the root", function()
    local panel, toolkit, data = setup()
    panel:setSource(SOURCE)
    toolkit:frame()
    T.ok(data.active > 0)
    panel:destroy()
    T.eq(toolkit:count(), 0)
    T.eq(data.active, 0)
    T.eq(toolkit.roots[1].alive, false)
    T.eq(toolkit.created, toolkit.released)
end)
