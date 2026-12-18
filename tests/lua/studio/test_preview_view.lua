-- groups: openui,library,framecraft
-- load: studio/lua/files.txt
-- The shared View (lua/framecraft) drawing through the preview toolkit and the mock data,
-- from hand-built trees. This does not need the OpenUI runtime.
local _, ns, T = ...
local FC = ns.FrameCraft
local Studio = ns.Studio

local function newHost()
    local host = { log = {} }
    function host.send(op, id, ...)
        host.log[#host.log + 1] = { op = op, id = id, n = select("#", ...), ... }
        if op == "measure" then
            local text, size, maxWidth = ...
            local width = #text * size * 0.5
            local line = math.floor(size * 1.25 + 0.5)
            if maxWidth and maxWidth > 0 and width > maxWidth then
                return maxWidth, line * math.ceil(width / maxWidth)
            end
            return width, line
        end
    end
    function host.count(op)
        local n = 0
        for i = 1, #host.log do
            if host.log[i].op == op then n = n + 1 end
        end
        return n
    end
    -- key -> { id, kind, last props record, last rect record } for widgets that are alive.
    function host.widgets()
        local byId, byKey = {}, {}
        for i = 1, #host.log do
            local r = host.log[i]
            if r.op == "create" then
                byId[r.id] = { id = r.id, kind = r[2], key = r[3] }
            elseif r.op == "release" then
                byId[r.id] = nil
            elseif byId[r.id] and string.sub(r.op, 1, 6) == "props." then
                byId[r.id].props = r
            elseif byId[r.id] and r.op == "rect" then
                byId[r.id].rect = r
            end
        end
        for _, w in pairs(byId) do byKey[w.key] = w end
        return byKey
    end
    -- The live check widget with this label (role names inside a component are the
    -- renderer's business, so checks are found by what they show).
    function host.text(text)
        for _, w in pairs(host.widgets()) do
            if w.kind == "text" and w.props and w.props[1] == text then return w end
        end
        return nil
    end
    function host.bar(value, max)
        for _, w in pairs(host.widgets()) do
            if w.kind == "bar" and w.props and w.props[1] == value and w.props[2] == max then return w end
        end
        return nil
    end
    function host.check(label)
        for _, w in pairs(host.widgets()) do
            if w.kind == "check" and w.props and w.props[1] == label then return w end
        end
        return nil
    end
    return host
end

local function node(kind, path, props, statementId)
    return { type = kind, path = path, props = props or {}, statementId = statementId }
end

local function gathering()
    return node("Panel", "root", {
        title = "Gathering dashboard",
        width = 320,
        children = {
            node("Row", "root/c1", { children = {
                node("Text", "root/c1/c1", { content = "123g 45s 67c" }, "gold"),
                node("ProgressBar", "root/c1/c2", { label = "Bags", value = 37, maximum = 68 }, "bags"),
            } }, "overview"),
            node("ProgressBar", "root/c2", { label = "Mithril Ore", value = 23, maximum = 50, icon = 134400 }, "ore"),
            node("Checklist", "root/c3", { title = "Tonight", items = { "Visit trainer", "Check mail" } }, "goals"),
        },
    }, "root")
end

local function setup()
    local host = newHost()
    local toolkit = Studio.PreviewToolkit.new(host)
    local data = Studio.MockData.new()
    local errors = {}
    local view = FC.View.new({
        toolkit = toolkit, data = data, store = {}, panelId = "p1", title = "Fallback",
        onError = function(message) errors[#errors + 1] = message end,
    })
    return view, toolkit, data, host, errors
end

T.test("a tree becomes commands only after the tick the view asked for", function()
    local view, toolkit, _, host, errors = setup()
    view:setTree(gathering(), true)
    T.eq(host.count("schedule"), 1)
    T.eq(host.count("create"), 0)
    T.eq(toolkit:tick(), 1)
    T.eq(errors, {})
    T.eq(host.count("root.create"), 1)
    T.ok(host.count("create") >= 8)
    local widgets = host.widgets()
    T.ok(host.text("123g 45s 67c"), "money")
    T.ok(host.text("37 / 68"), "bag slots")
    T.ok(host.text("Mithril Ore"), "item name")
    T.ok(host.text("23 / 50"), "item count against the goal")
    T.ok(host.bar(23, 50), "item bar")
    T.ok(host.bar(37, 68), "bag bar")
    T.eq(host.check("Check mail").props.op, "props.check")
    T.eq(host.check("Visit trainer").props[2], false)
    -- Every live widget was given props and a rectangle inside the window.
    for key, w in pairs(widgets) do
        T.ok(w.props, key .. " has no props")
        T.ok(w.rect, key .. " has no rect")
        T.ok(w.rect[1] >= 0 and w.rect[2] >= 0 and w.rect[1] + w.rect[3] <= 320, key .. " is outside")
    end
end)

local LIVE = table.concat({
    'root = Panel("Gathering dashboard", [gold, ore])',
    'gold = Text(@Money(money.copper))',
    'ore = Column(@Each(items.rows, "i", ProgressBar(i.name, i.count, 50)))',
    'money = Query("money", {}, {copper: 0})',
    'items = Query("items", {itemIds: [3858]}, {rows: []})',
}, "\n")

local function live()
    local host = newHost()
    local toolkit = Studio.PreviewToolkit.new(host)
    local data = Studio.MockData.new()
    local panel = FC.Renderer.new({ toolkit = toolkit, data = data, store = {}, panelId = "p1",
        title = "Fallback" })
    panel:setSource(LIVE)
    return panel, toolkit, data, host
end

T.test("a poked mock value repaints in place without new widgets", function()
    local _, toolkit, data, host = live()
    toolkit:tick()
    T.ok(host.text("Mithril Ore"), "mock item name")
    T.ok(host.text("23 / 50"), "mock item count against the goal")
    local created, schedules = host.count("create"), host.count("schedule")
    local moneyId = host.text("123g 45s 67c").id
    T.eq(data:poke("money", nil, 990000), true)
    T.eq(host.count("schedule"), schedules + 1)
    toolkit:tick()
    toolkit:tick()
    T.eq(host.text("99g 0s 0c").id, moneyId, "the same text widget shows the new amount")
    data:poke("item", 3858, 50)
    toolkit:tick()
    toolkit:tick()
    T.ok(host.text("50 / 50"))
    T.ok(host.bar(50, 50))
    T.eq(host.count("create"), created)
    T.eq(host.count("release"), 0)
end)

T.test("a toggle from the page ticks the checklist and survives a repaint", function()
    local view, toolkit, _, host = setup()
    view:setTree(gathering(), true)
    toolkit:tick()
    local check = host.check("Check mail")
    T.eq(check.props[2], false)
    T.eq(toolkit:dispatch(check.id, "toggle", true), true)
    toolkit:tick()
    T.eq(host.check("Check mail").props[2], true)
    T.eq(host.check("Check mail").id, check.id, "the same widget was updated in place")
    T.eq(host.check("Visit trainer").props[2], false)
    T.eq(view.store.components.goals.checked["Check mail"], true)
end)

T.test("destroy releases every widget, the root and the data subscriptions", function()
    local panel, toolkit, data, host = live()
    toolkit:tick()
    T.eq(data:subscriptionCount(), 2)
    panel:destroy()
    T.eq(host.count("release"), host.count("create"))
    T.eq(host.count("root.destroy"), 1)
    T.eq(host.count("warn"), 0)
    T.eq(toolkit.widgetCount, 0)
    T.eq(data:subscriptionCount(), 0)
end)
