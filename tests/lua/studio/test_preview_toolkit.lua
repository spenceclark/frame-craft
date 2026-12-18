-- groups: openui,library,framecraft
-- load: studio/lua/files.txt
-- The preview toolkit (docs/contracts.md section 5.1) against a stub host that records the
-- flat command records the page would receive.
local _, ns, T = ...
local Toolkit = ns.Studio.PreviewToolkit

local unpack = unpack or table.unpack

-- A stub page: records every command, answers "measure" with fixed-pitch metrics.
local function newHost(measure)
    local host = { log = {} }
    function host.send(op, id, ...)
        local record = { op = op, id = id, n = select("#", ...), ... }
        host.log[#host.log + 1] = record
        if op == "measure" and measure ~= false then
            local text, size, maxWidth = ...
            local width = #text * size * 0.5
            if maxWidth and width > maxWidth then return maxWidth, size * 2 end
            return width, size
        end
    end
    function host.ops(op)
        local out = {}
        for i = 1, #host.log do
            if host.log[i].op == op then out[#out + 1] = host.log[i] end
        end
        return out
    end
    function host.last(op)
        local found = host.ops(op)
        return found[#found]
    end
    return host
end

local function args(record)
    local out = {}
    for i = 1, record.n do out[i] = record[i] == nil and "<nil>" or record[i] end
    return out
end

T.test("new needs a host with send", function()
    T.raises(function() Toolkit.new(nil) end)
    T.raises(function() Toolkit.new({}) end)
end)

T.test("roots: create, props, size, destroy", function()
    local host = newHost()
    local tk = Toolkit.new(host)
    local root = tk:createRoot("panel-1")
    tk:setRootProps(root, { title = "Gathering" })
    tk:setRootSize(root, 320, 140)
    tk:destroyRoot(root)
    T.eq(#host.log, 4)
    T.eq(host.log[1].op, "root.create")
    T.eq(args(host.log[1]), { "panel-1" })
    T.eq(host.log[2].op, "root.props")
    T.eq(host.log[2].id, root.id)
    T.eq(args(host.log[2]), { "Gathering" })
    T.eq(host.log[3].op, "root.size")
    T.eq(args(host.log[3]), { 320, 140 })
    T.eq(host.log[4].op, "root.destroy")
    T.eq(host.log[4].id, root.id)
end)

T.test("create sends kind and key, ids are unique", function()
    local host = newHost()
    local tk = Toolkit.new(host)
    local root = tk:createRoot("p")
    local a = tk:create(root, "text", "root/children:1#text")
    local b = tk:create(root, "bar", "root/children:2#bar")
    T.ok(a.id ~= b.id and a.id ~= root.id)
    local created = host.ops("create")
    T.eq(#created, 2)
    T.eq(created[1].id, a.id)
    T.eq(args(created[1]), { root.id, "text", "root/children:1#text" })
    T.eq(args(created[2]), { root.id, "bar", "root/children:2#bar" })
    T.eq(tk.widgetCount, 2)
end)

T.test("create rejects unknown kinds and dead roots", function()
    local tk = Toolkit.new(newHost())
    local root = tk:createRoot("p")
    T.raises(function() tk:create(root, "button", "k") end)
    tk:destroyRoot(root)
    T.raises(function() tk:create(root, "text", "k") end)
    T.raises(function() tk:create(nil, "text", "k") end)
end)

T.test("text props are flattened, colour by field or nil for theme default", function()
    local host = newHost()
    local tk = Toolkit.new(host)
    local root = tk:createRoot("p")
    local w = tk:create(root, "text", "k")
    tk:setProps(w, { text = "Hello", size = 16, color = { r = 1, g = 0.82, b = 0, a = 1 }, align = "right", wrap = true })
    T.eq(args(host.last("props.text")), { "Hello", 16, "right", true, 1, 0.82, 0, 1 })
    tk:setProps(w, { text = "Plain" })
    T.eq(args(host.last("props.text")), { "Plain", 12, "left", false, "<nil>", "<nil>", "<nil>", "<nil>" })
    tk:setProps(w, { text = "Positional", size = 10, color = { 0.5, 0.25, 1 }, align = "nope" })
    T.eq(args(host.last("props.text")), { "Positional", 10, "left", false, 0.5, 0.25, 1, 1 })
end)

T.test("bar, check, icon and rect props", function()
    local host = newHost()
    local tk = Toolkit.new(host)
    local root = tk:createRoot("p")
    local bar = tk:create(root, "bar", "b")
    tk:setProps(bar, { value = 23, max = 50, color = { r = 0.2, g = 0.8, b = 0.3, a = 1 }, text = "23 / 50" })
    T.eq(args(host.last("props.bar")), { 23, 50, "23 / 50", 0.2, 0.8, 0.3, 1 })
    tk:setProps(bar, { value = 1, max = 2 })
    T.eq(args(host.last("props.bar")), { 1, 2, "<nil>", "<nil>", "<nil>", "<nil>", "<nil>" })

    local check = tk:create(root, "check", "c")
    tk:setProps(check, { label = "Check mail", checked = true })
    T.eq(args(host.last("props.check")), { "Check mail", true })
    tk:setProps(check, { label = "Check mail" })
    T.eq(args(host.last("props.check")), { "Check mail", false })

    local icon = tk:create(root, "icon", "i")
    tk:setProps(icon, { itemId = 3858, size = 24 })
    T.eq(args(host.last("props.icon")), { "<nil>", 3858, 24, "<nil>" })
    tk:setProps(icon, { texture = "coin", size = 16 })
    T.eq(args(host.last("props.icon")), { "coin", "<nil>", 16, "<nil>" })

    local rect = tk:create(root, "rect", "r")
    tk:setProps(rect, { color = { r = 0, g = 0, b = 0, a = 0.5 } })
    T.eq(args(host.last("props.rect")), { 0, 0, 0, 0.5 })
end)

T.test("only scalars cross the boundary", function()
    local host = newHost()
    local tk = Toolkit.new(host)
    local root = tk:createRoot("p")
    local kinds = { "text", "bar", "check", "icon", "rect" }
    for i = 1, #kinds do
        local w = tk:create(root, kinds[i], "k" .. i)
        tk:setProps(w, { text = "t", label = "l", color = { r = 1, g = 1, b = 1, a = 1 }, value = 1, max = 2 })
        tk:setRect(w, 1, 2, 3, 4)
        tk:on(w, "click", function() end)
        tk:release(w)
    end
    tk:schedule(function() end)
    tk:measureText("abc", 12, 100)
    tk:destroyRoot(root)
    for i = 1, #host.log do
        local record = host.log[i]
        T.ok(type(record.op) == "string" and type(record.id) == "number")
        for j = 1, record.n do
            local kind = type(record[j])
            T.ok(kind == "nil" or kind == "string" or kind == "number" or kind == "boolean",
                record.op .. " sent a " .. kind)
        end
    end
end)

T.test("setRect sends content coordinates", function()
    local host = newHost()
    local tk = Toolkit.new(host)
    local w = tk:create(tk:createRoot("p"), "rect", "k")
    tk:setRect(w, 10, 20.5, 300, 12)
    T.eq(host.last("rect").id, w.id)
    T.eq(args(host.last("rect")), { 10, 20.5, 300, 12 })
end)

T.test("events: on registers once, dispatch runs the Lua handler", function()
    local host = newHost()
    local tk = Toolkit.new(host)
    local root = tk:createRoot("p")
    local check = tk:create(root, "check", "c")
    local seen = {}
    tk:on(check, "toggle", function(checked) seen[#seen + 1] = checked end)
    tk:on(check, "toggle", function(checked) seen[#seen + 1] = { second = checked } end)
    T.eq(#host.ops("on"), 1)
    T.eq(args(host.last("on")), { "toggle" })
    T.eq(tk:dispatch(check.id, "toggle", true), true)
    T.eq(tk:dispatch(check.id, "toggle", nil), true)
    T.eq(seen, { { second = true }, { second = false } })
    T.eq(tk:dispatch(check.id, "click"), false)
    T.eq(tk:dispatch(9999, "toggle", true), false)
    T.raises(function() tk:on(check, "hover", function() end) end)

    local clicks = 0
    local rect = tk:create(root, "rect", "r")
    tk:on(rect, "click", function(...) clicks = clicks + 1 + select("#", ...) end)
    tk:dispatch(rect.id, "click", "ignored")
    T.eq(clicks, 1)
end)

T.test("release drops the widget and its handlers; later calls only warn", function()
    local host = newHost()
    local tk = Toolkit.new(host)
    local w = tk:create(tk:createRoot("p"), "check", "c")
    local fired = false
    tk:on(w, "toggle", function() fired = true end)
    tk:release(w)
    T.eq(host.last("release").id, w.id)
    T.eq(tk.widgetCount, 0)
    T.eq(tk:dispatch(w.id, "toggle", true), false)
    T.eq(fired, false)
    local before = #host.log
    tk:setProps(w, { label = "x" })
    tk:setRect(w, 0, 0, 1, 1)
    tk:release(w)
    T.eq(#host.ops("warn"), 3)
    T.eq(#host.log, before + 3)
end)

T.test("destroyRoot releases the widgets that are still alive", function()
    local host = newHost()
    local tk = Toolkit.new(host)
    local root = tk:createRoot("p")
    local a = tk:create(root, "text", "a")
    local b = tk:create(root, "text", "b")
    tk:release(a)
    tk:destroyRoot(root)
    local released = host.ops("release")
    T.eq(#released, 2)
    T.eq(released[2].id, b.id)
    T.eq(host.log[#host.log].op, "root.destroy")
    T.eq(tk.widgetCount, 0)
end)

T.test("schedule asks for one tick per frame and tick runs the queue once", function()
    local host = newHost()
    local tk = Toolkit.new(host)
    local order = {}
    tk:schedule(function() order[#order + 1] = "a" end)
    tk:schedule(function()
        order[#order + 1] = "b"
        tk:schedule(function() order[#order + 1] = "late" end)
    end)
    T.eq(#host.ops("schedule"), 1)
    T.eq(tk:pending(), 2)
    T.eq(tk:tick(), 2)
    T.eq(order, { "a", "b" })
    T.eq(#host.ops("schedule"), 2)   -- the callback scheduled during the tick asked again
    T.eq(tk:pending(), 1)
    T.eq(tk:tick(), 1)
    T.eq(order, { "a", "b", "late" })
    T.eq(tk:tick(), 0)
    T.raises(function() tk:schedule("not a function") end)
end)

T.test("tick runs every callback and then raises the first error", function()
    local tk = Toolkit.new(newHost())
    local ran = 0
    tk:schedule(function() error("first") end)
    tk:schedule(function() ran = ran + 1 end)
    local ok, err = pcall(function() return tk:tick() end)
    T.eq(ok, false)
    T.ok(string.find(tostring(err), "first", 1, true))
    T.eq(ran, 1)
    T.eq(tk:pending(), 0)
end)

T.test("measureText returns what the host measured", function()
    local host = newHost()
    local tk = Toolkit.new(host)
    local w, h = tk:measureText("abcd", 10, nil)
    T.eq({ w, h }, { 20, 10 })
    T.eq(args(host.last("measure")), { "abcd", 10, "<nil>" })
    w, h = tk:measureText("abcdefghij", 10, 30)
    T.eq({ w, h }, { 30, 20 })
    T.eq(args(host.last("measure")), { "abcdefghij", 10, 30 })
    tk:measureText(nil, nil, nil)
    T.eq(args(host.last("measure")), { "", 12, "<nil>" })
end)

T.test("measureText falls back to an estimate when the host cannot measure", function()
    local tk = Toolkit.new(newHost(false))
    local w, h = tk:measureText("abcd", 10, nil)
    T.eq({ w, h }, { 20, 12.5 })
    w, h = tk:measureText("abcdefghij", 10, 20)
    T.eq(w, 20)
    T.ok(h > 12.5)
end)

T.test("a timer is drawn as a bar from the mock's plain numbers", function()
    local host = newHost()
    local mock = ns.Studio.MockData.new(ns.Studio.MockCharacter)
    local tk = Toolkit.new(host, { readTimer = function(key) return mock:timer(key) end })
    local root = tk:createRoot("p")
    local w = tk:create(root, "timer", "t")
    T.eq(args(host.last("create"))[2], "bar", "the page only knows bars")
    tk:setProps(w, { timer = "cooldown:853", color = { r = 1, g = 0.5, b = 0, a = 1 } })
    T.eq(args(host.last("props.bar")), { 38, 60, "22s", 1, 0.5, 0, 1 })
    tk:setProps(w, { timer = "cooldown:498" })
    T.eq({ args(host.last("props.bar"))[1], args(host.last("props.bar"))[3] }, { 1, "Ready" })
    tk:setProps(w, { timer = "nonsense" })
    T.eq(args(host.last("props.bar"))[3], "--")
    local bare = Toolkit.new(newHost())
    local w2 = bare:create(bare:createRoot("q"), "timer", "t")
    bare:setProps(w2, { timer = "cooldown:853" })
end)

T.test("a unit bar is drawn as a bar from the mock's health and power", function()
    local host = newHost()
    local mock = ns.Studio.MockData.new(ns.Studio.MockCharacter)
    local tk = Toolkit.new(host, { readUnit = function(key) return mock:unit(key) end })
    local w = tk:create(tk:createRoot("p"), "unitbar", "u")
    T.eq(args(host.last("create"))[2], "bar")
    tk:setProps(w, { unit = "health:player", color = { r = 0, g = 1, b = 0, a = 1 } })
    T.eq(args(host.last("props.bar")), { 3420, 4211, "3,420 / 4,211", 0, 1, 0, 1 })
    tk:setProps(w, { unit = "health:pet" })
    T.eq(args(host.last("props.bar"))[3], "--")
end)

T.test("a slider sends its range and reports a number on change", function()
    local host = newHost()
    local tk = Toolkit.new(host)
    local w = tk:create(tk:createRoot("p"), "slider", "s")
    T.eq(args(host.last("create"))[2], "slider")
    tk:setProps(w, { value = 50, min = 10, max = 200, step = 10 })
    T.eq(args(host.last("props.slider")), { 50, 10, 200, 10 })
    local seen = {}
    tk:on(w, "change", function(v) seen[#seen + 1] = v end)
    T.eq(tk:dispatch(w.id, "change", 120), true)
    T.eq(tk:dispatch(w.id, "change", "x"), false, "only numbers cross")
    T.eq(seen, { 120 })
end)

T.test("a portrait is a labelled icon placeholder", function()
    local host = newHost()
    local tk = Toolkit.new(host)
    local w = tk:create(tk:createRoot("p"), "icon", "i")
    tk:setProps(w, { portrait = "party1", size = 48 })
    local sent = args(host.last("props.icon"))
    T.eq({ sent[1], sent[3] }, { "portrait of party1", 48 })
end)

T.test("an icon with a timer key shows the time left as the game writes it", function()
    local host = newHost()
    local mock = ns.Studio.MockData.new(ns.Studio.MockCharacter)
    local tk = Toolkit.new(host, { readTimer = function(key) return mock:timer(key) end })
    local w = tk:create(tk:createRoot("p"), "icon", "i")
    local function shown(timer)
        tk:setProps(w, { size = 32, timer = timer })
        return args(host.last("props.icon"))[4]
    end
    T.eq(shown("aura:player:19838"), "3m", "125 seconds left")
    T.eq(shown("aura:player:21084"), "18")
    T.eq(shown("aura:player:465"), "<nil>", "no duration: a plain icon")
    T.eq(shown("cooldown:498"), "<nil>", "ready")
    T.eq(shown(nil), "<nil>")
end)
