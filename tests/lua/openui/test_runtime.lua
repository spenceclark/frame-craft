-- groups: openui
-- The runtime API of docs/contracts.md section 4: result shape, entry resolution, validation and
-- recovery (language.md sections 2.2 and 8), diagnostics, limits.
local _, ns, T = ...
local O = ns.OpenUI
local fmt = O.util.formatNumber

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

local anyComponent = S("component", { names = {} })
local children = S("array", { items = anyComponent, maxItems = 8 })
local lib = {
    id = "test", version = "1.0.0", root = "Panel",
    componentOrder = { "Panel", "Row", "Column", "Text", "ProgressBar", "ItemTracker", "Checklist", "GoldBalance", "BagCapacity", "Badge", "Slot" },
    components = {
        Panel = { name = "Panel", props = { P("title", true, S("string", { maxLength = 80 })), P("children", true, children), P("width", false, S("number", { minimum = 160, maximum = 600 })) } },
        Row = { name = "Row", props = { P("children", true, children), P("gap", false, S("number", { minimum = 0 })) } },
        Column = { name = "Column", props = { P("children", true, children), P("gap", false, S("number")) } },
        Text = { name = "Text", props = { P("content", true, S("string")), P("size", false, S("number", { minimum = 8, maximum = 32 })), P("color", false, S("string", { format = "color" })) } },
        ProgressBar = { name = "ProgressBar", props = { P("label", true, S("string")), P("value", true, S("number")), P("maximum", true, S("number")), P("color", false, S("string", { format = "color" })) } },
        ItemTracker = { name = "ItemTracker", props = { P("itemId", true, S("number", { integer = true, minimum = 1 })), P("goal", true, S("number", { minimum = 1 })) } },
        Checklist = { name = "Checklist", props = { P("title", true, S("string")), P("items", true, S("array", { items = S("string", { maxLength = 40 }), maxItems = 4 })) } },
        GoldBalance = { name = "GoldBalance", props = { P("label", false, S("string")) } },
        BagCapacity = { name = "BagCapacity", props = { P("label", false, S("string")) } },
        -- Defaults: a required prop with a default, an optional prop with a default, an enum.
        Badge = { name = "Badge", props = { P("text", true, S("string"), { default = "new" }), P("tone", false, S("string", { enum = { "info", "warn" } }), { default = "info" }), P("flag", false, S("boolean")) } },
        -- A single component slot and a mixed union.
        Slot = { name = "Slot", props = { P("child", true, anyComponent), P("extra", false, S("anyOf", { options = { S("string"), S("number") } })) } },
    },
    formats = {
        color = function(value) return value == "red" or value == "green" or value:match("^#%x%x%x%x%x%x$") ~= nil end,
    },
}

local function parse(source, opts)
    return O.parse(source, lib, opts)
end

local function codes(result)
    local out = {}
    for i = 1, #result.errors do
        local e = result.errors[i]
        out[i] = e.code .. "@" .. tostring(e.statementId)
    end
    table.sort(out)
    return out
end

local function find(result, code)
    for i = 1, #result.errors do
        if result.errors[i].code == code then return result.errors[i] end
    end
    return nil
end

-- --------------------------------------------------------------------------------------------
-- Namespace and helpers

T.test("namespace: null, array, isArray and formatNumber", function()
    T.ok(O.null ~= nil)
    T.ok(not O.isArray(O.null))
    local list = O.array({})
    T.ok(O.isArray(list))
    T.ok(not O.isArray({}))
    T.ok(O.isArray(O.array()))
    T.raises(function() O.null.x = 1 end)
    T.eq(type(O.VERSION), "string")
    T.eq(O.LANG_VERSION, "1.0")
end)

T.test("formatNumber prints like JavaScript on every Lua version", function()
    T.eq(fmt(3), "3")
    T.eq(fmt(3.0), "3")
    T.eq(fmt(-7), "-7")
    T.eq(fmt(0), "0")
    T.eq(fmt(-0.0), "0")
    T.eq(fmt(0.5), "0.5")
    T.eq(fmt(-12.25), "-12.25")
    T.eq(fmt(0.1 + 0.2), "0.30000000000000004")
    T.eq(fmt(1 / 3), "0.3333333333333333")
    T.eq(fmt(1e21), "1e+21")
    T.eq(fmt(123456789012), "123456789012")
    T.eq(fmt(1e-7), "1e-7")
    T.eq(fmt(0.000001), "0.000001")
    T.eq(fmt(2 ^ 53), "9007199254740992")
    T.eq(fmt(1e15), "1000000000000000")
    T.eq(fmt(1.5e300), "1.5e+300")
    T.eq(fmt(math.huge), "Infinity")
    T.eq(fmt(-math.huge), "-Infinity")
    T.eq(fmt(0 / 0), "NaN")
end)

-- --------------------------------------------------------------------------------------------
-- Result shape

T.test("the spec example parses to the documented tree", function()
    local result = parse(table.concat({
        'root = Panel("Gathering dashboard", [overview, materials, goals], 320)',
        "overview = Row([gold, bags])",
        'gold = GoldBalance("Gold")',
        'bags = BagCapacity("Bags")',
        "materials = Column([heading, ore, stone])",
        'heading = Text("Materials", 16)',
        "ore = ItemTracker(3858, 50)",
        "stone = ItemTracker(7912, 20)",
        'goals = Checklist("Tonight", ["Visit trainer", "Gather materials", "Check mail"])',
    }, "\n"))
    T.eq(result.errors, {})
    T.eq(result.unresolved, {})
    T.eq(result.orphans, {})
    T.eq(result.statements, { "root", "overview", "gold", "bags", "materials", "heading", "ore", "stone", "goals" })
    T.eq(result.state, {})
    T.eq(result.incomplete, false)
    T.eq(result.finished, true)
    T.eq(result.fatal, false)
    T.eq(result.nodeCount, 9)
    T.eq(O.summarize(result).root, {
        type = "Panel",
        props = {
            title = "Gathering dashboard",
            width = 320,
            children = {
                { type = "Row", props = { children = {
                    { type = "GoldBalance", props = { label = "Gold" } },
                    { type = "BagCapacity", props = { label = "Bags" } },
                } } },
                { type = "Column", props = { children = {
                    { type = "Text", props = { content = "Materials", size = 16 } },
                    { type = "ItemTracker", props = { itemId = 3858, goal = 50 } },
                    { type = "ItemTracker", props = { itemId = 7912, goal = 20 } },
                } } },
                { type = "Checklist", props = { title = "Tonight", items = { "Visit trainer", "Gather materials", "Check mail" } } },
            },
        },
    })
    local root = result.root
    T.ok(O.isNode(root))
    T.eq(root.statementId, "root")
    T.eq(root.path, "root")
    T.ok(O.isArray(root.props.children))
    T.eq(root.props.children[2].path, "root/children:2")
    T.eq(root.props.children[2].statementId, "materials")
    T.eq(root.props.children[2].props.children[1].path, "root/children:2/children:1")
    T.ok(O.isArray(root.props.children[3].props.items))
end)

T.test("inline components have a path and no statementId", function()
    local result = parse('root = Panel("p", [Row([Text("a"), Text("b")])])')
    local row = result.root.props.children[1]
    T.eq(row.statementId, nil)
    T.eq(row.path, "root/children:1")
    T.eq(row.props.children[2].path, "root/children:1/children:2")
end)

T.test("an object that looks like a node is still plain data", function()
    local result = parse('root = Panel("p", [{type: "Text", props: {content: "x"}}, Text("real")])')
    T.eq(#result.root.props.children, 1)
    T.eq(result.root.props.children[1].props.content, "real")
    T.eq(codes(result), { "type-mismatch@root" })
end)

T.test("explicit null stays in a list as OpenUI.null and unresolved names are left out", function()
    local result = parse('root = Panel("p", [Text("a"), null, missing])')
    local kids = result.root.props.children
    T.eq(#kids, 2)
    T.ok(kids[2] == O.null)
    T.eq(result.unresolved, { "missing" })
    T.eq(result.errors, {})
end)

T.test("summarize gives the canonical fixture form", function()
    local summary = O.summarize(parse('page = Panel("p", [x])\n$s = 1'))
    T.eq(summary.root, { type = "Panel", props = { title = "p", children = {} } })
    T.ok(O.isArray(summary.root.props.children))
    T.eq(summary.errors, { { code = "no-root", statementId = "page" } })
    T.eq(summary.unresolved, { "x" })
    T.eq(summary.orphans, {})
    T.eq(summary.incomplete, false)
    T.eq(summary.state, { ["$s"] = 1 })
    T.eq(summary.statements, { "page", "$s" })
    T.ok(O.summarize(parse("")).root == O.null)
end)

-- --------------------------------------------------------------------------------------------
-- Entry (language.md section 2.2)

T.test("entry: the root statement wins wherever it is", function()
    local result = parse('page = Panel("fallback", [])\nroot = Panel("root", [])')
    T.eq(result.root.props.title, "root")
    T.eq(result.errors, {})
    T.eq(result.orphans, { "page" })
end)

T.test("entry: first call to the library root component renders with a warning", function()
    local result = parse('t = Text("x")\npage = Panel("fallback", [t])\nother = Panel("second", [])')
    T.eq(result.root.props.title, "fallback")
    T.eq(result.root.path, "page")
    T.eq(result.fatal, false)
    T.eq(#result.errors, 1)
    T.eq(result.errors[1].code, "no-root")
    T.eq(result.errors[1].severity, "warning")
    T.eq(result.orphans, { "other" })
end)

T.test("entry: no usable entry is a fatal no-root with no orphans", function()
    local result = parse('t = Text("x")')
    T.eq(result.root, nil)
    T.eq(result.fatal, true)
    T.eq(codes(result), { "no-root@nil" })
    T.eq(result.errors[1].severity, nil)
    T.eq(result.orphans, {})
end)

T.test("entry: root that is not a component is fatal and keeps orphans", function()
    local result = parse('root = "hello"\nother = Text("x")')
    T.eq(result.root, nil)
    T.eq(result.fatal, true)
    T.eq(codes(result), { "no-root@root" })
    T.eq(result.errors[1].source, "parser")
    T.eq(result.orphans, { "other" })
    local dynamic = parse('root = $a ? x : y\nx = Text("x")\ny = 5')
    T.eq(dynamic.errors[1].source, "runtime")
end)

T.test("entry: missing entry is not an error while streaming", function()
    local session = O.new({ library = lib })
    session:append('t = Text("x")\n')
    T.eq(session:getResult().errors, {})
    T.eq(session:getResult().root, nil)
    T.eq(session:getResult().fatal, false)
    session:finish()
    T.eq(codes(session:getResult()), { "no-root@nil" })
end)

T.test("text without statements is parse-failed, empty text is no-root", function()
    T.eq(codes(parse("I cannot help with that.")), { "parse-failed@nil" })
    T.eq(parse("I cannot help with that.").fatal, true)
    T.eq(codes(parse("")), { "no-root@nil" })
    T.eq(codes(parse("  \n// only a comment\n")), { "no-root@nil" })
end)

-- --------------------------------------------------------------------------------------------
-- Validation and recovery (language.md section 8)

T.test("unknown component: dropped from a list, reported with the available names", function()
    local result = parse('root = Panel("p", [Text("a"), chart])\nchart = Chart([1, 2])')
    T.eq(#result.root.props.children, 1)
    local err = find(result, "unknown-component")
    T.eq(err.statementId, "chart")
    T.eq(err.component, "Chart")
    T.eq(err.source, "parser")
    T.ok(err.hint:find("Panel, Row, Column", 1, true), err.hint)
    T.eq(err.line, 2)
    T.eq(err.col, 9)
end)

T.test("missing-required: the component is dropped and the error has the 8.3 shape", function()
    local result = parse('root = Panel("p", [Text("a"), bar])\nbar = ProgressBar("Ore", 5)')
    T.eq(#result.root.props.children, 1)
    T.eq(#result.errors, 1)
    local err = result.errors[1]
    T.eq(err.source, "parser")
    T.eq(err.code, "missing-required")
    T.eq(err.statementId, "bar")
    T.eq(err.component, "ProgressBar")
    T.eq(err.path, "/maximum")
    T.eq(err.message, 'missing required field "/maximum"')
    T.eq(err.hint, "Signature: ProgressBar(label*, value*, maximum*, color). * marks required")
    T.eq(err.severity, nil)
    T.eq(err.line, 2)
    T.eq(err.col, 7)
end)

T.test("null-required: dropped", function()
    local result = parse('root = Panel("p", [Text(null), Text("b")])')
    T.eq(#result.root.props.children, 1)
    T.eq(codes(result), { "null-required@root" })
    T.eq(result.errors[1].path, "/content")
end)

T.test("type-mismatch: an optional prop is removed, a required prop drops the component", function()
    local result = parse('root = Panel("p", [a, b])\na = Text("ok", "big")\nb = Text(12)')
    local kids = result.root.props.children
    T.eq(#kids, 1)
    T.eq(kids[1].props.content, "ok")
    T.eq(kids[1].props.size, nil)
    T.eq(codes(result), { "type-mismatch@a", "type-mismatch@b" })
    T.ok(find(result, "type-mismatch").message:find("expects a number", 1, true))
end)

T.test("type-mismatch: range, integer, maxLength and format are checked", function()
    local result = parse(table.concat({
        'root = Panel("p", [a, b, c, d, e], 50)',
        'a = Text("small", 2)',
        "b = ItemTracker(1.5, 3)",
        'c = Text("ok", 12, "chartreuse")',
        'd = Text("ok", 12, "#00ff00")',
        'e = Checklist("c", ["' .. string.rep("x", 41) .. '", "fine"])',
    }, "\n"))
    T.eq(codes(result), { "type-mismatch@a", "type-mismatch@b", "type-mismatch@c", "type-mismatch@e", "type-mismatch@root" })
    local kids = result.root.props.children
    T.eq(#kids, 4)
    T.eq(result.root.props.width, nil)
    T.eq(kids[1].props.size, nil)
    T.eq(kids[2].props.color, nil)
    T.eq(kids[3].props.color, "#00ff00")
    T.eq(kids[4].props.items, { "fine" })
    for i = 1, #result.errors do
        if result.errors[i].statementId == "e" then T.eq(result.errors[i].path, "/items/0") end
    end
end)

T.test("type-mismatch: a list prop needs brackets and list items are dropped one by one", function()
    local result = parse('root = Panel("p", [c, "plain", {a: 1}, 5, d])\nc = Column(Text("bare"))\nd = Checklist("t", ["a", 2, null, "b"])')
    T.eq(#result.root.props.children, 1)
    T.eq(result.root.props.children[1].props.items, { "a", "b" })
    T.eq(codes(result), {
        "type-mismatch@c", "type-mismatch@d", "type-mismatch@d",
        "type-mismatch@root", "type-mismatch@root", "type-mismatch@root",
    })
end)

T.test("type-mismatch: too many list items are cut to maxItems", function()
    local result = parse('root = Panel("p", [Checklist("t", ["1", "2", "3", "4", "5", "6"])])')
    T.eq(result.root.props.children[1].props.items, { "1", "2", "3", "4" })
    T.eq(codes(result), { "type-mismatch@root" })
    T.ok(result.errors[1].message:find("at most 4", 1, true), result.errors[1].message)
end)

T.test("excess-args: extra arguments are dropped and the component renders", function()
    local result = parse('root = Panel("p", [GoldBalance("Gold", 1, 2)])')
    T.eq(result.root.props.children[1].props.label, "Gold")
    T.eq(codes(result), { "excess-args@root" })
    T.eq(result.errors[1].component, "GoldBalance")
end)

T.test("defaults fill missing, null and invalid arguments", function()
    local result = parse('root = Panel("p", [Badge(), Badge(null, "loud"), Badge("x", "warn", true)])')
    local kids = result.root.props.children
    T.eq(#kids, 3)
    T.eq(kids[1].props, { text = "new", tone = "info" })
    T.eq(kids[2].props, { text = "new", tone = "info" })
    T.eq(kids[3].props, { text = "x", tone = "warn", flag = true })
    T.eq(codes(result), { "type-mismatch@root" })
end)

T.test("component slots take any component; unions take any matching option", function()
    local result = parse('root = Panel("p", [Slot(Text("in"), 5), Slot(Text("in"), "s"), Slot(Text("in"), true), Slot("data")])')
    local kids = result.root.props.children
    T.eq(#kids, 3)
    T.eq(kids[1].props.child.path, "root/children:1/child")
    T.eq(kids[1].props.extra, 5)
    T.eq(kids[2].props.extra, "s")
    T.eq(kids[3].props.extra, nil)
    T.eq(codes(result), { "type-mismatch@root", "type-mismatch@root" })
end)

T.test("an invalid child drops only itself, the parent and siblings render", function()
    local result = parse('root = Panel("p", [Row([Text(), Text("kept")]), Text("sibling")])')
    T.eq(#result.root.props.children, 2)
    T.eq(#result.root.props.children[1].props.children, 1)
    T.eq(codes(result), { "missing-required@root" })
end)

T.test("inline Query and Mutation are reported in value positions only", function()
    local result = parse('root = Panel("p", [Text("a"), Query("t", {}, {}), Text(Mutation("m", {}) == null ? "null" : "set")])')
    T.eq(#result.root.props.children, 2)
    T.eq(result.root.props.children[2].props.content, "null")
    T.eq(codes(result), { "inline-reserved@root" })
end)

T.test("a statement without an expression is dropped and reported", function()
    local result = parse('root = Panel("p", [a])\na =\nb = )')
    T.eq(result.unresolved, { "a" })
    T.eq(codes(result), { "invalid-statement@a", "invalid-statement@b" })
    T.eq(find(result, "invalid-statement").line, 2)
end)

T.test("a reference cycle is unresolved where it closes", function()
    local result = parse('root = Panel("p", [a])\na = Column([b])\nb = Column([a])')
    T.eq(result.unresolved, { "a" })
    T.eq(result.errors, {})
    local a = result.root.props.children[1]
    T.eq(#a.props.children, 1)
    T.eq(#a.props.children[1].props.children, 0)
    T.eq(parse("root = root").unresolved, { "root" })
end)

T.test("an error in a statement used twice is reported once", function()
    local result = parse('root = Panel("p", [t, t])\nt = Text("x", "big")')
    T.eq(#result.root.props.children, 2)
    T.eq(codes(result), { "type-mismatch@t" })
end)

T.test("required props that are null because of an unresolved name are reported at stream end only", function()
    local session = O.new({ library = lib })
    session:append('root = Panel("p", [t])\nt = Text(later)\n')
    T.eq(session:getResult().errors, {})
    T.eq(#session:getResult().root.props.children, 0)
    session:finish()
    T.eq(codes(session:getResult()), { "null-required@t" })
    T.eq(session:getResult().unresolved, { "later" })
end)

T.test("type errors in completed statements are reported while streaming, enum errors wait", function()
    local session = O.new({ library = lib })
    session:append('root = Panel("p", [a, b])\na = Text(5)\nb = Badge("x", "loud")\n')
    T.eq(codes(session:getResult()), { "type-mismatch@a" })
    session:finish()
    T.eq(codes(session:getResult()), { "type-mismatch@a", "type-mismatch@b" })
end)

T.test("getDiagnostics is the error list of the current result", function()
    local session = O.new({ library = lib })
    session:append('root = Panel("p", [Nope()])\n')
    session:finish()
    T.ok(session:getDiagnostics() == session:getResult().errors)
    T.eq(session:getDiagnostics()[1].code, "unknown-component")
end)

-- --------------------------------------------------------------------------------------------
-- Limits and robustness

local function limitOf(result)
    T.eq(result.root, nil)
    T.eq(result.fatal, true)
    T.eq(#result.errors, 1)
    T.eq(result.errors[1].code, "limit-exceeded")
    return result.errors[1].limit
end

T.test("limit: source bytes", function()
    T.eq(limitOf(parse('root = Panel("' .. string.rep("x", 70000) .. '", [])')), "source")
    T.eq(limitOf(parse('root = Panel("p", [])    ', { limits = { maxSourceBytes = 10 } })), "source")
    local session = O.new({ library = lib, limits = { maxSourceBytes = 30 } })
    session:append('root = Panel("p", [])\n')
    T.eq(session:getResult().root.type, "Panel")
    session:append("x = 1234567890\n")
    T.eq(limitOf(session:getResult()), "source")
    session:append("more")
    session:finish()
    T.eq(limitOf(session:getResult()), "source")
end)

T.test("limit: statements", function()
    T.eq(limitOf(parse('root = Panel("p", [])\n' .. string.rep("x = 1\n", 256))), "statements")
    T.eq(parse('root = Panel("p", [])\n' .. string.rep("x = 1\n", 255)).fatal, false)
end)

T.test("limit: nodes", function()
    T.eq(limitOf(parse('root = Panel("p", [a, a, a, a, a, a, a, a])\na = Row([b, b, b, b, b, b, b, b])\nb = Row([c, c, c, c, c, c, c, c])\nc = Text("x")')), "nodes")
    T.eq(limitOf(parse('root = Panel("p", [Text("a"), Text("b")])', { limits = { maxNodes = 2 } })), "nodes")
    T.eq(parse('root = Panel("p", [Text("a"), Text("b")])', { limits = { maxNodes = 3 } }).nodeCount, 3)
end)

T.test("limit: component depth", function()
    local deep = 'root = Panel("p", [' .. string.rep("Column([", 24) .. string.rep("])", 24) .. "])"
    T.eq(limitOf(parse(deep)), "depth")
    local ok = 'root = Panel("p", [' .. string.rep("Column([", 23) .. string.rep("])", 23) .. "])"
    T.eq(parse(ok).nodeCount, 24)
end)

T.test("limit: expression nesting cannot overflow the Lua stack", function()
    T.eq(limitOf(parse("root = " .. string.rep("[", 60000))), "depth")
    T.eq(limitOf(parse("root = " .. string.rep("(", 30000) .. "1" .. string.rep(")", 30000))), "depth")
    T.eq(limitOf(parse("root = " .. string.rep("!", 60000) .. "1")), "depth")
    T.eq(limitOf(parse("root = " .. string.rep("1 ? ", 15000) .. "1")), "depth")
    T.eq(limitOf(parse("root = 1" .. string.rep(" + 1", 15000))), "depth")
    T.eq(limitOf(parse("root = a" .. string.rep(".b", 30000))), "depth")
    T.eq(limitOf(parse("root = " .. string.rep("{a:", 20000))), "depth")
end)

T.test("limit: reference chains, evaluation work and string growth are bounded", function()
    local lines = { 'root = Panel("p", [Text(s0)])' }
    for i = 0, 40 do lines[#lines + 1] = "s" .. fmt(i) .. " = s" .. fmt(i + 1) .. " + s" .. fmt(i + 1) end
    lines[#lines + 1] = 's41 = "' .. string.rep("x", 1000) .. '"'
    local result = parse(table.concat(lines, "\n"))
    T.ok(limitOf(result) == "text" or limitOf(result) == "steps")
    local loops = 'root = Panel("p", [Text("" + @Count(@Each(big, "a", @Each(big, "b", @Each(big, "c", 1)))))])\nbig = [' .. string.rep("1,", 200) .. "]"
    T.eq(limitOf(parse(loops)), "steps")
end)

T.test("garbage input never raises", function()
    local samples = {
        "\0\1\2\255\254", "root = ", "= = =", "root == 5", "$ = 1", "@ = 1", "root = @", "root = $",
        "root = Panel(", "root = Panel)", "root = ]]]]", "root = {{{:::", 'root = "', "root = '\\",
        "root = Panel(\"p\", [Text(\"a\" +", "root = 1e", "root = -", "root = a.", "root = a[", "root = ?:",
        "root = Panel(\"p\", [@Each(1, 2, 3), @Sort(), @Filter(), @Round(\"x\", \"y\"), @Set(), @Run(), @Reset(1)])",
        "```", "```openui", "]]>openui:content\nroot = Panel(\"p\", [])", "root = Panel(\"p\", [])\r\n\r\n",
        string.rep("a = b\n", 50), "root = Action([1, 2])", "root = Query()", "root = Mutation()",
        "root = Panel(\"p\", [Text(\"\\ud83d\"), Text(\"\\uZZZZ\"), Text(\"\\u00\")])",
    }
    for i = 1, #samples do
        local result = parse(samples[i])
        T.eq(type(result.errors), "table", "sample " .. fmt(i))
        T.eq(result.finished, true)
        O.summarize(result)
        local session = O.new({ library = lib })
        for j = 1, #samples[i] do session:append(samples[i]:sub(j, j)) end
        session:finish()
        T.eq(session:getResult(), result, "sample " .. fmt(i) .. " streamed")
    end
end)

T.test("append ignores non-string chunks and a disposed session is inert", function()
    local session = O.new({ library = lib })
    session:append(nil)
    session:append(42)
    session:append('root = Panel("p", [])')
    T.eq(session:getSource(), 'root = Panel("p", [])')
    session:dispose()
    session:append("more")
    session:finish()
    T.eq(session:getSource(), "")
    T.eq(session:getResult().root, nil)
    T.eq(session:getResult().errors, {})
end)

T.test("a throwing onUpdate callback does not break the session", function()
    local session = O.new({ library = lib, onUpdate = function() error("boom") end })
    session:append('root = Panel("p", [])\n')
    session:finish()
    T.eq(session:getResult().root.type, "Panel")
end)

T.test("parse works without a library or with an empty one", function()
    local result = O.parse('root = Panel("p", [])')
    T.eq(result.root, nil)
    T.eq(result.errors[1].code, "unknown-component")
    T.eq(O.parse('root = Panel("p", [])', {}).fatal, true)
end)

T.test("line and column point at the offending argument", function()
    local result = parse('// comment\n\nroot = Panel("p", [\n  Text("a",\n       "big"),\n])\n')
    local err = result.errors[1]
    T.eq(err.code, "type-mismatch")
    T.eq(err.line, 5)
    T.eq(err.col, 8)
end)

T.test("schema extras from the registry: minLength, minItems, required object keys", function()
    local extras = {
        root = "Box",
        componentOrder = { "Box", "Item" },
        components = {
            Box = { name = "Box", props = { P("children", true, S("array", { items = anyComponent })) } },
            Item = { name = "Item", props = {
                P("name", false, S("string", { minLength = 2 })),
                P("tags", false, S("array", { items = S("string"), minItems = 2 })),
                P("point", false, S("object", { properties = { x = S("number"), y = S("number") }, required = { "x", "y" } })),
            } },
        },
    }
    local result = O.parse(table.concat({
        'root = Box([Item("ab", ["a", "b"], {x: 1, y: 2}), Item("a"), Item(null, ["a"]), Item(null, null, {x: 1}), Item(null, null, {x: 1, y: "2"})])',
    }, "\n"), extras)
    local kids = result.root.props.children
    T.eq(#kids, 5)
    T.eq(kids[1].props, { name = "ab", tags = { "a", "b" }, point = { x = 1, y = 2 } })
    for i = 2, 5 do T.eq(kids[i].props, {}) end
    T.eq(codes(result), { "type-mismatch@root", "type-mismatch@root", "type-mismatch@root", "type-mismatch@root" })
    -- While streaming, "too short" may still grow: these wait for the end of the stream.
    local session = O.new({ library = extras })
    session:append('root = Box([a, b])\na = Item("a")\nb = Item(null, ["a"])\nc = 1')
    T.eq(session:getResult().errors, {})
    session:finish()
    T.eq(codes(session:getResult()), { "type-mismatch@a", "type-mismatch@b" })
end)

T.test("summarize, serialize and merge never raise on bad input", function()
    T.ok(O.summarize(nil).root == O.null)
    T.eq(O.summarize({}).errors, {})
    T.eq(O.serialize(nil, lib), "")
    T.eq(O.serialize(parse("root = " .. string.rep("[", 70000)), lib), "")
    T.eq(O.merge(nil, nil), "")
    T.eq(O.merge(5, {}), "")
    local current = 'root = Panel("p", [])'
    local merged, reason = O.merge(current, "x = " .. string.rep("(", 5000))
    T.eq(merged, current, "a patch that cannot be read leaves the program unchanged")
    T.eq(type(reason), "string")
    T.eq(select("#", O.merge(current, 'x = 1')), 1)
end)

T.test("parse coerces a missing source to an empty program", function()
    T.eq(codes(O.parse(nil, lib)), { "no-root@nil" })
    T.eq(codes(O.parse(42, lib)), { "no-root@nil" })
    T.eq(O.new():append('root = Panel("p", [])'):finish():getResult().fatal, true)
end)

T.test("an empty list default from a plain Lua table is still an array", function()
    local defaults = {
        root = "Box",
        components = {
            Box = { name = "Box", props = {
                P("children", false, S("array", { items = anyComponent }), { default = {} }),
                P("tags", false, S("array", { items = S("string") }), { default = { "a" } }),
                P("meta", false, S("object"), { default = {} }),
            } },
        },
    }
    local result = O.parse("root = Box()", defaults)
    T.eq(result.errors, {})
    T.ok(O.isArray(result.root.props.children))
    T.ok(O.isArray(result.root.props.tags))
    T.ok(not O.isArray(result.root.props.meta))
    T.ok(result.root.props.tags ~= defaults.components.Box.props[2].default, "defaults are copied")
end)

T.test("an evaluation limit hit while streaming is held until finish and then decided again", function()
    local session = O.new({ library = lib, limits = { maxNodes = 3 } })
    session:append('root = Panel("p", [a, a, a])\na = Text("x")\nb = 1\n')
    T.eq(limitOf(session:getResult()), "nodes")
    T.eq(session:getResult().finished, false)
    session:append('c = 2\n')
    T.eq(limitOf(session:getResult()), "nodes")
    -- A later statement replaces root; the stream end evaluates the final program.
    session:append('root = Panel("small", [a])\n')
    session:finish()
    T.eq(session:getResult().fatal, false)
    T.eq(session:getResult().root.props.title, "small")
    T.eq(session:getResult(), O.parse(session:getSource(), lib, { limits = { maxNodes = 3 } }))
end)
