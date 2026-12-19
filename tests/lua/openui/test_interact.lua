-- groups: openui
-- OpenUI.mount (lua/openui/interact.lua): action plans, tools for Query and Mutation, form state
-- and events (language.md sections 5.2, 5.3 and 6; docs/contracts.md section 4). The upstream
-- level 2 fixtures run in tests/python/conformance; these cover what they do not.
local _, ns, T = ...
local O = ns.OpenUI
local NULL = O.null

local function S(kind, extra)
    local t = { kind = kind }
    if extra then for k, v in pairs(extra) do t[k] = v end end
    return t
end
local function P(name, required, schema, extra)
    local t = { name = name, required = required, schema = schema }
    if extra then for k, v in pairs(extra) do t[k] = v end end
    return t
end

local any = S("component", { names = {} })
local lib = {
    id = "interact", version = "1.0.0", root = "Stack",
    componentOrder = { "Stack", "Form", "Text", "Button", "Input" },
    components = {
        Stack = { name = "Stack", props = { P("children", true, S("array", { items = any })) } },
        Form = { name = "Form", props = { P("name", true, S("string")), P("children", true, S("array", { items = any })) } },
        Text = { name = "Text", props = { P("text", true, S("any")) } },
        Button = { name = "Button", props = { P("label", true, S("string")), P("action", false, S("any")) } },
        Input = { name = "Input", props = { P("name", true, S("string")), P("value", false, S("string"), { binding = true }) } },
    },
    actions = {
        Copy = { name = "Copy", params = { P("text", true, S("string")), P("note", false, S("string")) } },
    },
}

-- Mounts `source` with `tools`; returns the mount, the session and the list of events.
local function mount(source, tools)
    local events = {}
    local session = O.new({ library = lib })
    local ui = O.mount(session, {
        tools = tools or {},
        onEvent = function(e) events[#events + 1] = e end,
    })
    session:append(source)
    session:finish()
    ui:start()
    return ui, session, events
end

local function click(ui, id)
    local node, formName = ui:find(id)
    T.ok(node ~= nil, "no node for " .. id)
    return ui:run(node, "action", formName)
end

local function textOf(ui, id)
    return (ui:find(id)).props.text
end

T.test("a later @Set sees the value an earlier @Set wrote", function()
    local ui, session = mount(table.concat({
        "$a = 1",
        "$b = 0",
        "root = Stack([go])",
        "go = Button(\"Go\", Action([@Set($a, $a + 1), @Set($b, $a * 10)]))",
    }, "\n"))
    T.ok(click(ui, "go"))
    T.eq(session:getResult().state["$a"], 2)
    T.eq(session:getResult().state["$b"], 20)
end)

T.test("@Reset restores the declared default, and null for an undeclared name", function()
    local ui, session = mount(table.concat({
        "$a = 3",
        "root = Stack([set, reset])",
        "set = Button(\"Set\", Action([@Set($a, 9), @Set($c, 1)]))",
        "reset = Button(\"Reset\", @Reset($a, $c))",
    }, "\n"))
    click(ui, "set")
    T.eq(session:getResult().state["$a"], 9)
    T.eq(session:getResult().state["$c"], 1)
    click(ui, "reset")
    T.eq(session:getResult().state["$a"], 3)
    T.eq(session:getResult().state["$c"], NULL)
end)

T.test("a plain list of actions is data and a click on it does nothing", function()
    local ui, session, events = mount(table.concat({
        "$a = 1",
        "root = Stack([go])",
        "go = Button(\"Go\", [@Set($a, 2), @ToAssistant(\"x\")])",
    }, "\n"))
    T.eq(click(ui, "go"), false)
    T.eq(session:getResult().state["$a"], 1)
    T.eq(#events, 0)
end)

T.test("a mutation's reference reads its status, data and error", function()
    local tools = { save = function(args) return { id = 7, title = args.title } end }
    local ui, session = mount(table.concat({
        "$title = \"Bug\"",
        "root = Stack([go, status, saved])",
        "m = Mutation(\"save\", {title: $title})",
        "go = Button(\"Go\", @Run(m))",
        "status = Text(m.status)",
        "saved = Text(m.data.id)",
    }, "\n"), tools)
    T.eq(textOf(ui, "status"), "idle")
    T.eq(#session:getResult().unsupported, 0)
    T.ok(click(ui, "go"))
    T.eq(textOf(ui, "status"), "success")
    T.eq(textOf(ui, "saved"), 7)

    tools.save = function() error("disk full") end
    T.eq(click(ui, "go"), false)
    T.eq(textOf(ui, "status"), "error")
    local errors = ui:getErrors()
    T.eq(errors[#errors].code, "tool-error")
    T.eq(errors[#errors].statementId, "m")
end)

T.test("a missing tool fails the mutation with tool-not-found and stops the plan", function()
    local ui, _, events = mount(table.concat({
        "root = Stack([go])",
        "m = Mutation(\"nope\", {})",
        "go = Button(\"Go\", Action([@Run(m), @ToAssistant(\"after\")]))",
    }, "\n"), { other = function() return 1 end })
    T.eq(click(ui, "go"), false)
    T.eq(#events, 0)
    local err = ui:getErrors()[1]
    T.eq(err.code, "tool-not-found")
    T.ok(err.hint:find("other", 1, true) ~= nil, err.hint)
end)

T.test("a query runs once per set of arguments, and again on @Run", function()
    local calls = 0
    local tools = { count = function(args) calls = calls + 1; return { n = calls, kind = args.kind } end }
    local ui, session = mount(table.concat({
        "$kind = \"a\"",
        "$other = 0",
        "root = Stack([shown, same, change, again])",
        "q = Query(\"count\", {kind: $kind}, {n: 0})",
        "shown = Text(q.n)",
        "same = Button(\"Same\", @Set($other, 1))",
        "change = Button(\"Change\", @Set($kind, \"b\"))",
        "again = Button(\"Again\", @Run(q))",
    }, "\n"), tools)
    T.eq(calls, 1)
    T.eq(textOf(ui, "shown"), 1)
    click(ui, "same")
    T.eq(calls, 1)
    click(ui, "change")
    T.eq(calls, 2)
    T.eq(session:getResult().state["$kind"], "b")
    click(ui, "again")
    T.eq(calls, 3)
    T.eq(textOf(ui, "shown"), 3)
end)

T.test("a query that reads another query's result runs again when that result arrives", function()
    local seen = {}
    local tools = {
        first = function() return { id = 5 } end,
        second = function(args) seen[#seen + 1] = args.id; return { ok = true } end,
    }
    mount(table.concat({
        "root = Stack([Text(b.ok)])",
        "a = Query(\"first\", {}, {id: 0})",
        "b = Query(\"second\", {id: a.id}, {ok: false})",
    }, "\n"), tools)
    T.eq(seen[#seen], 5)
end)

T.test("custom actions send their params by name; an invalid argument makes them do nothing", function()
    local ui, _, events = mount(table.concat({
        "root = Stack([ok, bad])",
        "ok = Button(\"Ok\", @Copy(\"hi\"))",
        "bad = Button(\"Bad\", @Copy(\"hi\", 5))",
    }, "\n"))
    click(ui, "ok")
    T.eq(#events, 1)
    T.eq(events[1].type, "Copy")
    T.eq(events[1].params, { text = "hi" })
    T.eq(events[1].humanFriendlyMessage, "")
    T.eq(click(ui, "bad"), false)
    T.eq(#events, 1)
end)

T.test("form fields go with events inside their form; page events carry state and page fields", function()
    local ui, _, events = mount(table.concat({
        "$n = 1",
        "root = Stack([Form(\"f\", [inside, sendIn]), outside, sendOut])",
        "inside = Input(\"a\")",
        "sendIn = Button(\"In\", @ToAssistant(\"in\"))",
        "outside = Input(\"b\")",
        "sendOut = Button(\"Out\", @ToAssistant(\"out\", null))",
    }, "\n"))
    local _, form = ui:find("inside")
    T.eq(form, "f")
    ui:setField(form, "input", "a", "x")
    ui:setField(nil, "input", "b", "y")
    click(ui, "sendIn")
    click(ui, "sendOut")
    T.eq(events[1].formName, "f")
    T.eq(events[1].formState, { f = { a = { value = "x", componentType = "input" } } })
    T.eq(events[2].formName, nil)
    T.eq(events[2].params, nil)
    T.eq(events[2].formState, { ["$n"] = 1, b = { value = "y", componentType = "input" } })
end)

T.test("an event is a snapshot: later writes do not change it", function()
    local ui, _, events = mount(table.concat({
        "$v = [1]",
        "root = Stack([go])",
        "go = Button(\"Go\", Action([@ToAssistant(\"x\", $v), @Set($v, [2])]))",
    }, "\n"))
    click(ui, "go")
    T.eq(events[1].params.context[1], 1)
    T.eq(events[1].formState["$v"][1], 1)
end)

T.test("a failing event handler is reported, not raised", function()
    local session = O.new({ library = lib })
    local ui = O.mount(session, { onEvent = function() error("host broke") end })
    session:append("root = Stack([go])\ngo = Button(\"Go\", Action([@ToAssistant(\"x\"), @Set($a, 1)]))")
    session:finish()
    ui:start()
    T.ok(click(ui, "go"))
    T.eq(session:getResult().state["$a"], 1)
    T.eq(ui:getErrors()[1].code, "runtime-error")
end)

T.test("without a mount nothing changes: mutations are unsupported and read idle", function()
    local result = O.parse(table.concat({
        "root = Stack([Text(m.status)])",
        "m = Mutation(\"save\", {})",
    }, "\n"), lib)
    T.eq(result.root.props.children[1].props.text, "idle")
    T.eq(#result.unsupported, 1)
    T.eq(result.mutations, nil)
end)
