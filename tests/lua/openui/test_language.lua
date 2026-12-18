-- groups: openui
-- Language behaviour beyond the upstream fixtures: lexing, statement boundaries, expressions,
-- built-ins, @Each, state, actions, source preparation, edit merge, serialization, rules.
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
local children = S("array", { items = anyComponent })
local lib = {
    id = "test", version = "1.0.0", root = "Stack",
    componentOrder = { "Stack", "Card", "Text", "Tag", "Metric", "Button", "Input", "Data" },
    components = {
        Stack = { name = "Stack", props = { P("children", true, children), P("direction", false, S("string", { enum = { "row", "column" } })) } },
        Card = { name = "Card", props = { P("title", true, S("string")), P("children", false, children) } },
        Text = { name = "Text", props = { P("text", true, S("string")), P("variant", false, S("string", { enum = { "body", "heading" } })) } },
        Tag = { name = "Tag", props = { P("text", true, S("string")), P("color", false, S("string", { enum = { "gray", "green", "red" } })) } },
        Metric = { name = "Metric", props = { P("label", true, S("string")), P("value", true, S("number")) } },
        Button = { name = "Button", props = { P("label", true, S("string")), P("action", false, S("action", { any = true })), P("variant", false, S("string")), P("share", false, S("action", { names = { "CopyToClipboard" } })) } },
        Input = { name = "Input", props = { P("name", true, S("string")), P("placeholder", false, S("string")), P("value", false, S("string"), { binding = true }), P("rules", false, S("object")) } },
        -- Data(value): one prop without a constraint, to look at evaluated values.
        Data = { name = "Data", props = { P("value", false, S("any")) } },
    },
    functions = {
        Upper = { params = { P("text", true, S("string")) }, returns = S("string") },
        Pad = { params = { P("text", true, S("string")), P("width", false, S("number"), { default = 3 }) }, returns = S("string") },
        Boom = { params = {}, returns = S("string") },
        Wrong = { params = {}, returns = S("string") },
        Missing = { params = {}, returns = S("string") },
    },
    actions = {
        CopyToClipboard = { params = { P("text", true, S("string")), P("label", false, S("string")) } },
    },
}
local functions = {
    Upper = function(args) return string.upper(args.text) end,
    Pad = function(args) return args.text .. string.rep(".", args.width) end,
    Boom = function() error("kaboom") end,
    Wrong = function() return 5 end,
}

local function parse(source, opts)
    opts = opts or {}
    opts.functions = opts.functions or functions
    return O.parse(source, lib, opts)
end

-- Evaluates one expression through Data(...) and returns the summarized value.
local function value(expr, prelude)
    local result = parse((prelude or "") .. "root = Stack([Data(" .. expr .. ")])\n")
    local data = result.root and result.root.props.children[1]
    T.ok(data ~= nil, "Data node missing for " .. expr)
    local v = O.summarize({ root = data, errors = {}, state = {} }).root.props.value
    return v, result
end

local function codes(result)
    local out = {}
    for i = 1, #result.errors do
        out[i] = result.errors[i].code .. "@" .. tostring(result.errors[i].statementId)
    end
    table.sort(out)
    return out
end

local function texts(result)
    local out = {}
    local kids = result.root.props.children
    for i = 1, #kids do out[i] = kids[i].props.text end
    return out
end

-- --------------------------------------------------------------------------------------------
-- Lexing (language.md section 1.3)

T.test("strings: escapes of both quote styles", function()
    T.eq(value([["q\"d\\b\ttA\n\r\/"]]), "q\"d\\b\ttA\n\r/")
    T.eq(value([["\u0041\u00e9\u20ac\ud83d\ude00"]]), "A\195\169\226\130\172\240\159\152\128")
    T.eq(value([['it\'s \\ \n \t']]), "it's \\ \n \t")
    T.eq(value([['\q \" "']]), 'q " "', "any other escaped character is kept as is")
    T.eq(value([["\q \' '"]]), "q ' '")
    T.eq(value('"line one\nline two"'), "line one\nline two", "strings may hold raw newlines")
    T.eq(value('"caf\195\169 \230\151\165\230\156\172\232\170\158"'), "caf\195\169 \230\151\165\230\156\172\232\170\158")
    T.eq(value([["\ud83d"]]), "\239\191\189", "a lone surrogate becomes U+FFFD")
end)

T.test("numbers: forms, signs and the minus rule", function()
    T.eq(value("[0, 7, 3.25, 1e3, 2.5e-1, 1E+2, -4]"), { 0, 7, 3.25, 1000, 0.25, 100, -4 })
    T.eq(value("[1 -2, 3, 4 - 1, -5]"), { -1, 3, 3, -5 })
    T.eq(value("[(1) -2]"), { -1 }, "after ) a minus is subtraction")
    T.eq(value("[{a: 1} -2]"), { { a = 1 }, -2 }, "after } a minus starts a number")
    T.eq(value("[1\n-2]"), { 1, -2 }, "a newline is a token, so the minus starts a number")
    T.eq(value("[1.]"), { 1 }, "a dot without a digit is not part of the number")
    T.eq(value("[- 3, --3, -(-3)]"), { -3, 3, 3 })
    T.eq(value("9007199254740993"), 9007199254740992)
end)

T.test("operators: single & and | mean && and ||; unknown characters are skipped", function()
    T.eq(value("[1 & 0, 0 | 2, 1 && 2, 0 || 3]"), { 0, 2, 2, 3 })
    T.eq(value("[1; 2 ~ 3 ` 4]"), { 1, 2, 3, 4 })
    T.eq(value("a;b", "ab = 9\na = 1\nb = 2\n"), 1)
end)

T.test("comments: // and # outside strings, kept inside strings", function()
    local result = parse(table.concat({
        "# leading",
        "root = Stack([ // trailing",
        "  a, # inside brackets",
        "  b // another",
        "]) # done",
        'a = Text("x // y")',
        "b = Text('p # q') // z",
        "// c = Text(\"never\")",
    }, "\n"))
    T.eq(texts(result), { "x // y", "p # q" })
    T.eq(result.statements, { "root", "a", "b" })
    T.eq(value("[8 / 2, 8 /2/ 2]"), { 4, 2 }, "a single slash is division")
end)

-- --------------------------------------------------------------------------------------------
-- Statements (language.md section 1.4)

T.test("statements: names, skipped lines, CRLF and continuation in brackets", function()
    local result = parse('Hello there\nroot = Stack([\r\n  a,\r\n\r\n  B\r\n])\r\nthis is == prose\na = Text("a")\r\nB = Text("b")\r\n_x1 = 1\n- bullet = 2\n1bad = 3\n')
    T.eq(result.statements, { "root", "a", "B", "_x1" })
    T.eq(texts(result), { "a", "b" })
    T.eq(result.orphans, { "_x1" })
end)

T.test("statements: a ternary continues over lines until its last branch", function()
    local result = parse(table.concat({
        "$n = 3",
        "root = Stack([Text(a), Text(b), Text(c)])",
        "a = $n > 2",
        '  ? "big"',
        '  : "small"',
        "b = $n > 5 ?",
        '  "big" :',
        '  "small"',
        'c = $n > 5 ? "x" : $n > 2',
        '  ? "nested"',
        '  : "none"',
        'd = 1',
    }, "\n"))
    T.eq(texts(result), { "big", "small", "nested" })
    T.eq(result.statements, { "$n", "root", "a", "b", "c", "d" })
end)

T.test("statements: a mismatched closing bracket is skipped", function()
    local result = parse('root = Stack([Text("a")}, Text("b")}])\n')
    T.eq(texts(result), { "a", "b" })
    T.eq(result.errors, {})
    -- The skipped bracket leaves the stack alone, so Text( stays open until its own ")".
    local nested = parse('root = Stack([Text("a"}, Text("b")])\n')
    T.eq(texts(nested), { "a" })
    T.eq(codes(nested), { "type-mismatch@root" })
    T.eq(parse('root = Stack([Text("a")]))))\n').root.type, "Stack")
end)

T.test("statements: later duplicates win", function()
    local result = parse('root = Stack([t])\nt = Text("first")\nt = Text("second")\nt = Text("third")')
    T.eq(texts(result), { "third" })
    T.eq(result.statements, { "root", "t" })
end)

-- --------------------------------------------------------------------------------------------
-- Expressions (language.md sections 1.5 and 3)

T.test("precedence and associativity", function()
    T.eq(value("1 + 2 * 3 - 4 / 2"), 5)
    T.eq(value("10 - 2 - 3"), 5)
    T.eq(value("2 * 3 % 4"), 2)
    T.eq(value("(1 + 2) * 3"), 9)
    T.eq(value("1 + 2 > 2 == true"), true)
    T.eq(value("1 || 2 && 0"), 1)
    T.eq(value("0 && 1 || 2"), 2)
    T.eq(value("!0 && !!\"x\""), true)
    T.eq(value("-2 * -3"), 6)
    T.eq(value('1 ? 2 ? "a" : "b" : "c"'), "a")
    T.eq(value('0 ? "a" : 0 ? "b" : "c"'), "c", "the ternary is right-associative")
    T.eq(value('1 > 2 ? "a" : "b" + "c"'), "bc")
end)

T.test("coercion: toNumber, loose equality, string joins, zero divisors", function()
    T.eq(value('["5" * 2, "abc" * 2, true + 1, null + 1, " 12 " * 1, "0x10" * 1, "1e2" * 1, [] + 1, {} * 2]'),
        { 10, 0, 2, 1, 12, 16, 100, 1, 0 })
    T.eq(value('["a" + null, "a" + 1, 1 + 2 + "x", "x" + 1 + 2, "" + true, "" + [1, [2, null], "a"], "" + {a: 1}, "" + 1.5, "" + 1e21, "" + (0.1 + 0.2)]'),
        { "a", "a1", "3x", "x12", "true", "1,2,,a", "[object Object]", "1.5", "1e+21", "0.30000000000000004" })
    T.eq(value('[5 == "5", "" == 0, null == 0, null == null, "a" == "a", "a" != "b", true == 1, false == "", "abc" == 0, [1] == 1, [1, 2] == "1,2", {} == {}]'),
        { true, true, false, true, true, true, true, true, false, true, true, false })
    T.eq(value('[7 / 0, 7 % 0, -7 % 3, 7 % -3, 5.5 % 2, 3 >= "3", "10" > "9", null < 1, "b" > "a"]'),
        { 0, 0, -1, 1, 1.5, true, true, true, false })
    T.eq(value('[0 || "fallback", 0 && "no", "" || null, 1 && [], !"", !"0", !null, ![], -"3", -"x", -true]'),
        { "fallback", 0, O.null, {}, true, false, true, false, -3, 0, -1 })
end)

T.test("member access, pluck and indexing", function()
    local prelude = 'rows = [{name: "a", n: 1, tags: ["x", "y"]}, {name: "b"}]\no = {k: "v", 0: "zero", "two words": 2, nested: {deep: [10, 20]}}\nm = [[1, 2], [3, 4]]\nnothing = null\n'
    T.eq(value("[rows.name, rows.n, rows.length, rows[1].name, rows[0].tags[1], rows[5], rows[-1], rows[0.5]]", prelude),
        { { "a", "b" }, { 1, O.null }, 2, "b", "y", O.null, O.null, O.null })
    T.eq(value('[o.k, o["k"], o.0, o[0], o["two words"], o.nested.deep[1], o.missing, o.nested.missing.deeper]', prelude),
        { "v", "v", "zero", "zero", 2, 20, O.null, O.null })
    T.eq(value("[m[1][0], m.0, m.1, m.length, m[0].length]", prelude), { 3, { 1, 3 }, { 2, 4 }, 2, 2 })
    T.eq(value('[nothing.field, nothing[0], o[nothing], "str".length, 5.x, missing.field]', prelude),
        { O.null, O.null, O.null, O.null, O.null, O.null })
    T.eq(value("[Text(\"c\").text]"), { O.null }, "member access on a component is null")
end)

T.test("objects: key forms, optional commas, trailing commas", function()
    T.eq(value('{name: "x", "quoted key": 1, 2: "two", $s: 3, Card: 4, true: 5, 1.5: 6}'),
        { name = "x", ["quoted key"] = 1, ["2"] = "two", s = 3, Card = 4, ["true"] = 5, ["1.5"] = 6 })
    T.eq(value('{a: 1 b: 2, c: [1 2 3,],}'), { a = 1, b = 2, c = { 1, 2, 3 } })
    T.eq(value("{}"), {})
    T.eq(value("[]"), {})
    T.ok(O.isArray(parse("root = Stack([Data([])])").root.props.children[1].props.value))
    T.ok(not O.isArray(parse("root = Stack([Data({})])").root.props.children[1].props.value))
end)

T.test("references: any case, lost call arguments, components in expressions", function()
    T.eq(value("Total", "Total = 4\n"), 4)
    T.eq(value("[Count, count, count(1)]", "Count = 7\ncount = 8\n"), { 7, 8, 8, 1 }, "a lowercase name is never a call; its brackets are a separate group")
    T.eq(value("[Text(\"a\") == null, Text(\"a\") * 2, !Text(\"a\"), \"\" + Text(\"a\")]"), { false, 0, false, "[object Object]" })
end)

-- --------------------------------------------------------------------------------------------
-- Built-ins (language.md section 3.4)

T.test("builtins: aggregates", function()
    local p = 'n = [3, "4", null, true]\ne = []\n'
    T.eq(value("[@Count(n), @Count(e), @Count(5), @Count(null), @Count(\"abc\")]", p), { 4, 0, 0, 0, 0 })
    T.eq(value("[@First(n), @Last(n), @First(e), @Last(5)]", p), { 3, true, O.null, O.null })
    T.eq(value("[@Sum(n), @Sum(e), @Sum(1), @Avg(n), @Avg(e), @Avg(\"x\")]", p), { 8, 0, 0, 2, 0, 0 })
    T.eq(value("[@Min(n), @Max(n), @Min(e), @Max(e), @Min(3), @Max([-5, -2])]", p), { 0, 4, 0, 0, 0, -2 })
end)

T.test("builtins: Filter", function()
    local p = 'rows = [{s: "open", n: 1, who: {name: "Ann"}}, {s: "closed", n: 5, who: {name: "Bob"}}, {s: "open", n: 10}]\n'
    T.eq(value('@Filter(rows, "s", "==", "open").n', p), { 1, 10 })
    T.eq(value('@Filter(rows, "s", "!=", "open").n', p), { 5 })
    T.eq(value('[@Filter(rows, "n", ">", 1).n, @Filter(rows, "n", "<", "5").n, @Filter(rows, "n", ">=", 5).n, @Filter(rows, "n", "<=", 5).n]', p),
        { { 5, 10 }, { 1 }, { 5, 10 }, { 1, 5 } })
    T.eq(value('@Filter(rows, "s", "contains", "los").n', p), { 5 })
    T.eq(value('@Filter(rows, "who.name", "==", "Bob").n', p), { 5 })
    T.eq(value('@Filter(rows, "n", null, 5).n', p), { 5 }, "a missing op means ==")
    T.eq(value('@Filter(rows, "n", "~~", 5)', p), {}, "an unknown op matches nothing")
    T.eq(value('@Filter([1, 2, 3, "2"], "", "==", 2)', p), { 2, "2" }, "an empty field tests the elements")
    T.eq(value('@Filter("nope", "n", "==", 1)', p), {})
    T.ok(O.isArray(parse('root = Stack([Data(@Filter(5, "a", "==", 1))])').root.props.children[1].props.value))
end)

T.test("builtins: Sort is stable, numeric-aware and locale-like", function()
    T.eq(value('@Sort(["b", "B", "a", "\195\169", "Z", "e", "f", "A", "\195\137"], "")'),
        { "a", "A", "b", "B", "e", "\195\169", "\195\137", "f", "Z" })
    T.eq(value('@Sort(["10", "9", "100", 1], "")'), { 1, "9", "10", "100" })
    T.eq(value('@Sort(["b", "a", "c"], "", "desc")'), { "c", "b", "a" })
    T.eq(value('@Sort([{n: 2, id: "a"}, {n: 1, id: "b"}, {n: 2, id: "c"}, {n: 1, id: "d"}], "n").id'), { "b", "d", "a", "c" })
    T.eq(value('@Sort([{n: 2, id: "a"}, {n: 1, id: "b"}, {n: 2, id: "c"}, {n: 1, id: "d"}], "n", "desc").id'), { "a", "c", "b", "d" })
    T.eq(value('@Sort([{k: "b"}, {k: null}, {k: "a"}], "k").k'), { O.null, "a", "b" })
    T.eq(value('@Sort([{p: {q: 2}}, {p: {q: 1}}], "p.q")'), { { p = { q = 1 } }, { p = { q = 2 } } })
    T.eq(value('[@Sort("x", ""), @Sort(null, ""), @Sort(5, "a", "desc")]'), { "x", O.null, 5 })
    T.eq(value('@Sort(["item 10", "item 9", "Item 1", "-x", " y", "1z"], "")'), { " y", "-x", "1z", "Item 1", "item 10", "item 9" })
end)

T.test("builtins: Round, Abs, Floor, Ceil on numbers and lists", function()
    T.eq(value("[@Round(2.5), @Round(-2.5), @Round(2.4), @Round(1.005, 2), @Round(1234.5678, 2), @Round(1234.5678, -2), @Round(\"3.7\"), @Round(null)]"),
        { 3, -2, 2, 1, 1234.57, 1200, 4, 0 })
    T.eq(value("[@Abs(-3), @Abs(\"-2.5\"), @Floor(2.7), @Floor(-2.2), @Ceil(2.1), @Ceil(-2.9), @Abs(null)]"),
        { 3, 2.5, 2, -3, 3, -2, 0 })
    T.eq(value("@Round([1.26, [2.34, null], \"3.99\"], 1)"), { 1.3, { 2.3, 0 }, 4 })
    T.eq(value("@Floor(rows.amount)", "rows = [{amount: 1.9}, {amount: 2.1}, {}]\n"), { 1, 2, 0 })
end)

T.test("Each: binds the loop variable, shadows statements, nests, and skips invalid items", function()
    local result = parse(table.concat({
        'root = Stack(@Each(rows, "t", Card(t.title, @Each(t.tags, "t", Tag(t)))))',
        'rows = [{title: "A", tags: ["x", "y"]}, {title: "B", tags: []}, {tags: ["z"]}]',
        't = "the statement t"',
    }, "\n"))
    local cards = result.root.props.children
    T.eq(#cards, 2, "the card without a title is dropped")
    T.eq(cards[1].props.title, "A")
    T.eq(cards[1].props.children[2].props.text, "y")
    T.eq(cards[1].path, "root/children@1")
    T.eq(cards[1].props.children[2].path, "root/children@1/children@2")
    T.eq(#cards[2].props.children, 0)
    T.eq(codes(result), { "null-required@root" })
    T.eq(result.unresolved, {})
    T.eq(result.orphans, { "t" }, "the loop variable is not a reference to the statement t")
    T.eq(value('[@Each([1, 2, 3], "n", n * 2), @Each(5, "n", n), @Each([1], "n"), @Each([1, 2], "n", other)]', "other = 9\n"),
        { { 2, 4, 6 }, {}, {}, { 9, 9 } })
    T.eq(value('@Each([1, 2], "n", inner)', "inner = n\n"), {}, "the loop variable is not visible inside a referenced statement")
end)

T.test("custom functions: positional arguments, defaults, errors", function()
    T.eq(value('[@Upper("hi"), @Pad("a"), @Pad("a", 1), @Pad("a", null)]'), { "HI", "a...", "a.", "a..." })
    local v, result = value('[@Upper(3), @Upper(), @Upper("x", "y"), @Upper(null), @Upper($unset), @Upper(nope), @Pad("a", "wide")]')
    T.eq(v, { O.null, O.null, "X", O.null, O.null, O.null, "a..." })
    T.eq(codes(result), { "excess-args@root", "missing-required@root", "null-required@root", "type-mismatch@root", "type-mismatch@root" })
    v, result = value('[@Upper(1 + 2), @Boom(), @Wrong(), @Missing(), @Nope(1), @upper("x")]')
    T.eq(v, { O.null, O.null, O.null, O.null, O.null, O.null })
    T.eq(codes(result), { "runtime-error@root", "runtime-error@root", "runtime-error@root", "runtime-error@root", "unknown-function@root", "unknown-function@root" })
    for i = 1, #result.errors do
        if result.errors[i].code == "runtime-error" then T.eq(result.errors[i].source, "runtime") end
        if result.errors[i].code == "unknown-function" then
            T.ok(result.errors[i].hint:find("@Count", 1, true) and result.errors[i].hint:find("@Upper", 1, true))
        end
    end
end)

T.test("custom function errors wait for the end of the stream", function()
    local session = O.new({ library = lib, functions = functions })
    session:append('root = Stack([Data(@Upper(3)), Data(@Nope())])\nnext = 1')
    T.eq(codes(session:getResult()), { "unknown-function@root" })
    session:finish()
    T.eq(codes(session:getResult()), { "type-mismatch@root", "unknown-function@root" })
end)

-- --------------------------------------------------------------------------------------------
-- State (language.md section 5.1) and bindings (5.2)

T.test("state: defaults, auto-declaration, expression defaults in source order", function()
    local result = parse(table.concat({
        "$price = 100",
        "$tax = $price * 0.18",
        "$early = $late + 1",
        "$late = 5",
        "$list = [$price, base, @Count([1, 2])]",
        '$fn = @Upper("x")',
        "$act = @Set($price, 1)",
        "$q = data.rows",
        "base = 7",
        'data = Query("t", {}, {rows: [1]})',
        "root = Stack([Data($tax), Data($undeclared), Data($early)])",
    }, "\n"))
    T.eq(O.summarize(result).state, {
        ["$price"] = 100, ["$tax"] = 18, ["$early"] = 1, ["$late"] = 5, ["$list"] = { 100, 7, 2 },
        ["$fn"] = O.null, ["$act"] = O.null, ["$q"] = O.null, ["$undeclared"] = O.null,
    })
    T.ok(result.state["$undeclared"] == O.null)
    T.eq(result.root.props.children[1].props.value, 18)
    T.eq(result.errors, {})
    T.eq(result.orphans, {}, "statements read by a state default or a query are not orphans")
end)

T.test("state: a value set by the host or the user wins over the default and survives parsing", function()
    local session = O.new({ library = lib, state = { ["$a"] = "persisted", ["$gone"] = 1 } })
    session:append('$a = "default"\n$b = "default"\nroot = Stack([Text($a), Text($b)])\n')
    T.eq(texts(session:getResult()), { "persisted", "default" })
    T.eq(session:getResult().state["$gone"], 1, "parsing never deletes a key")
    local updates = 0
    session.onUpdate = function() updates = updates + 1 end
    session:setState("$b", "typed")
    T.eq(updates, 1)
    T.eq(texts(session:getResult()), { "persisted", "typed" })
    session:append('$b = "changed default"\n')
    session:finish()
    T.eq(texts(session:getResult()), { "persisted", "typed" })
end)

T.test("state: a default from a truncated statement is replaced when the statement completes", function()
    local session = O.new({ library = lib })
    session:append('root = Stack([Text($t)])\n$t = "par')
    T.eq(texts(session:getResult()), { "par" })
    session:append('tial"\n')
    T.eq(texts(session:getResult()), { "partial" })
end)

T.test("bindings: a $variable on a bindable prop is a binding, elsewhere a value", function()
    local result = parse('$q = "hi"\nroot = Stack([Input("s", $q, $q), Input("t", "p", "literal"), Input("u", "p", $q + "!")])')
    local kids = result.root.props.children
    T.eq(kids[1].props.placeholder, "hi")
    T.ok(O.isBinding(kids[1].props.value))
    T.eq(kids[1].props.value["$binding"], "$q")
    T.eq(kids[1].props.value.value, "hi")
    T.eq(kids[2].props.value, "literal")
    T.eq(kids[3].props.value, "hi!")
    T.eq(O.summarize(result).root.props.children[1].props.value, { ["$binding"] = "$q" })
    T.eq(result.errors, {})
end)

-- --------------------------------------------------------------------------------------------
-- Statement kinds and actions (language.md sections 2.1 and 6.3)

T.test("queries and mutations are parsed, never run, and reported as unsupported", function()
    local result = parse(table.concat({
        "root = Stack([Data(tickets.rows), Data(save), Data(tickets), Data($x)])",
        'tickets = Query("list", {status: filter}, {rows: [1, 2]}, 30)',
        'save = Mutation("create", {title: "t"})',
        '$x = Query("other", {}, {rows: []})',
        'filter = "open"',
    }, "\n"))
    local kids = result.root.props.children
    T.eq(kids[1].props.value, { 1, 2 })
    T.eq(kids[2].props.value, { status = "idle", data = O.null, error = O.null })
    T.eq(kids[3].props.value, { rows = { 1, 2 } })
    T.eq(kids[4].props.value, nil, "$x reads the state store, not the query result")
    T.eq(result.errors, {})
    T.eq(result.orphans, {}, "a statement read by query arguments is reachable")
    T.eq(#result.unsupported, 3)
    T.eq(result.unsupported[1].feature, "query")
    T.eq(result.unsupported[1].statementId, "tickets")
    T.eq(result.unsupported[2].feature, "mutation")
end)

T.test("actions: every action call is an Action of one action", function()
    local result = parse(table.concat({
        "$n = 1",
        "root = Stack([a, b, c, d, e, f])",
        'a = Button("A", @ToAssistant("Save", {id: $n + 1}))',
        'b = Button("B", Action([@Set($n, $n + 4), @Reset($n, $m), @Run(job), @OpenUrl("https://x.test"), step]))',
        'c = Button("C", [@Set($n, 2), @ToAssistant("x")])',
        'd = Button("D", $n == 1 ? @CopyToClipboard("copied") : null, null, @CopyToClipboard("link", "Label"))',
        'e = Button("E", @Action([@ToAssistant("via @Action")]))',
        'f = Button("F", Action([@CopyToClipboard(5), @CopyToClipboard(), @CopyToClipboard("ok", "l", "extra"), 7, null]))',
        'step = @ToAssistant("by reference")',
        'job = Mutation("create", {})',
    }, "\n"))
    local kids = O.summarize(result).root.props.children
    T.ok(O.isAction(result.root.props.children[1].props.action))
    T.eq(kids[1].props.action, { actions = { { action = "ToAssistant", args = { "Save", { id = 2 } } } } })
    T.eq(kids[2].props.action, { actions = {
        { action = "Set", args = { "$n", 5 } },
        { action = "Reset", args = { "$n", "$m" } },
        { action = "Run", args = { "job" } },
        { action = "OpenUrl", args = { "https://x.test" } },
        { action = "ToAssistant", args = { "by reference" } },
    } })
    T.eq(kids[3].props.action, {
        { actions = { { action = "Set", args = { "$n", 2 } } } },
        { actions = { { action = "ToAssistant", args = { "x" } } } },
    })
    T.eq(kids[4].props.action, { actions = { { action = "CopyToClipboard", args = { "copied" } } } })
    T.eq(kids[4].props.share, { actions = { { action = "CopyToClipboard", args = { "link", "Label" } } } })
    T.eq(kids[5].props.action, { actions = { { action = "ToAssistant", args = { "via @Action" } } } })
    T.eq(kids[6].props.action, { actions = { { action = "CopyToClipboard", args = { "ok", "l" } } } })
    T.eq(codes(result), { "excess-args@f", "missing-required@f", "type-mismatch@f" })
    T.eq(result.orphans, {})
    T.eq(result.state["$m"], O.null)
end)

-- --------------------------------------------------------------------------------------------
-- Source preparation (language.md section 1.2, prompt.md section 7)

T.test("fences: joined blocks, tags, code on the opening line, skipped script blocks", function()
    local result = parse(table.concat({
        "Intro prose with a `tick` and ```inline``` code.",
        "```openui root = Stack([a, b, c])",
        'a = Text("use ``` here")',
        "```",
        "between = Text(\"ignored\")",
        "```openui-js",
        'b = Text("script, skipped")',
        "```",
        "   ```",
        'b = Text("second block")',
        "```",
        "```lang",
        'c = Text("unterminated block")',
    }, "\n"))
    T.eq(texts(result), { "use ``` here", "second block", "unterminated block" })
    T.eq(result.statements, { "root", "a", "b", "c" })
    T.eq(result.errors, {})
end)

T.test("fences: a multi-line string shields a fence line; prose blocks fall back to outside text", function()
    local result = parse('```\nroot = Stack([a])\na = Text("one\n```\ntwo")\n```\n')
    T.eq(texts(result), { "one\n```\ntwo" })
    local outside = parse('root = Stack([a])\na = Text("outside")\n```js\nconsole.log(1)\n```\n')
    T.eq(texts(outside), { "outside" })
    local stray = parse('root = Stack([a])\na = Text("before stray fence")\n```\n')
    T.eq(texts(stray), { "before stray fence" })
    local comment = parse('```\n// a comment first\n\nroot = Stack([Text("after comment")])\n```\nprose = 1')
    T.eq(texts(comment), { "after comment" })
    T.eq(comment.statements, { "root" })
end)

T.test("marker lines: the last content section is the program", function()
    local stored = table.concat({
        "]]>openui:content?library=test%401.0.0",
        'root = Stack([Text("first attempt")])',
        "]]>openui:context",
        '{"formState":{"note":"x = 1"}}',
        "]]>openui:end",
        "]]>openui:content",
        'root = Stack([Text("second attempt")])',
        "]]>openui:context",
        "root = Stack([])",
        "]]>openui:end",
    }, "\n")
    T.eq(texts(parse(stored)), { "second attempt" })
    T.eq(texts(parse('root = Stack([Text("no markers")])\n]]>openui:end\n')), { "no markers" })
    T.eq(texts(parse('root = Stack([Text("cut off")]]>openui:content\nroot = Stack([Text("regenerated")])')), { "regenerated" })
    local session = O.new({ library = lib })
    for i = 1, #stored do session:append(stored:sub(i, i)) end
    session:finish()
    T.eq(texts(session:getResult()), { "second attempt" })
end)

-- --------------------------------------------------------------------------------------------
-- Edit merge (language.md section 7)

T.test("merge: replace, append, delete, collect unreachable statements", function()
    local current = 'root = Stack([a, b, c])\n$x = 1\na = Text("A")\nb = Text("B")\nc = Text("C")\nq = Query("t", {f: keep}, {})\nkeep = 1\n'
    local merged = O.merge(current, 'root = Stack([a, d])\nb = null\nd = Text("D")\na = Text("A2")\n')
    T.eq(merged, 'root = Stack([a, d])\n$x = 1\na = Text("A2")\nq = Query("t", {f: keep}, {})\nkeep = 1\nd = Text("D")')
    T.eq(O.merge(current, "$x = null\n"), 'root = Stack([a, b, c])\na = Text("A")\nb = Text("B")\nc = Text("C")\nq = Query("t", {f: keep}, {})\nkeep = 1')
    T.eq(O.merge('page = Stack([a])\na = Text("A")\nx = Text("X")', 'x = Text("X2")'), 'page = Stack([a])\na = Text("A")\nx = Text("X2")')
    T.eq(O.merge(current, ""), 'root = Stack([a, b, c])\n$x = 1\na = Text("A")\nb = Text("B")\nc = Text("C")\nq = Query("t", {f: keep}, {})\nkeep = 1')
    T.eq(O.merge("", 'root = Stack([])'), "root = Stack([])")
end)

T.test("merge: reads both texts like the parser (fences, comments, multi-line statements)", function()
    local current = '// header\nroot = Stack([\n  a, // first\n  b\n])\na = $n > 1\n  ? Text("many")\n  : Text("one")\nb = Text("B")\n$n = 2\n'
    local patch = 'Sure, here is the change:\n```openui\nb = Text("multi\nline")\n```\nAnything = else'
    local merged = O.merge(current, patch)
    T.eq(merged, 'root = Stack([\n  a, // first\n  b\n])\na = $n > 1\n  ? Text("many")\n  : Text("one")\nb = Text("multi\nline")\n$n = 2')
    local result = parse(merged)
    T.eq(texts(result), { "many", "multi\nline" })
    T.eq(result.statements, { "root", "a", "b", "$n" })
end)

-- --------------------------------------------------------------------------------------------
-- Serialization (language.md section 9.2)

T.test("serialize: entry first, named components as statements, children before parents", function()
    local source = table.concat({
        "$mode = \"a\"",
        'root = Stack([header, Card("Details", [Text("Body", "body"), tag, tag]), btn, field], "column")',
        'header = Text("Title \\"quoted\\"\\n", "heading")',
        'tag = Tag("new", "green")',
        'btn = Button("Go", Action([@Set($mode, "b"), @Reset($mode), @Run(q), @ToAssistant("hi", {k: [1, null, true], "two words": -2.5})]))',
        'field = Input("f", null, $mode, {required: true})',
        'q = Query("t", {}, {})',
    }, "\n")
    local result = parse(source)
    T.eq(result.errors, {})
    local text = O.serialize(result, lib)
    T.eq(text, table.concat({
        'root = Stack([header, Card("Details", [Text("Body", "body"), tag, tag]), btn, field], "column")',
        'header = Text("Title \\"quoted\\"\\n", "heading")',
        'tag = Tag("new", "green")',
        'btn = Button("Go", Action([@Set($mode, "b"), @Reset($mode), @Run(q), @ToAssistant("hi", {k: [1, null, true], "two words": -2.5})]))',
        'field = Input("f", null, $mode, {required: true})',
        '$mode = "a"',
    }, "\n"))
    local again = parse(text)
    T.eq(O.summarize(again).root, O.summarize(result).root)
    T.eq(O.summarize(again).state, O.summarize(result).state)
    T.eq(O.serialize(again, lib), text, "serialization is a fixed point")
end)

T.test("serialize: null holds an unfilled position and trailing nulls are trimmed", function()
    local result = parse('root = Stack([Button("Share", null, null, @CopyToClipboard("x")), Button("Plain", null, null, null)])')
    T.eq(O.serialize(result, lib), 'root = Stack([Button("Share", null, null, Action([@CopyToClipboard("x")])), Button("Plain")])')
    T.eq(O.serialize(parse("nothing = 1"), lib), "")
    T.eq(O.serialize(parse('page = Stack([])'), lib), "root = Stack([])", "the entry is always written as root")
end)

-- --------------------------------------------------------------------------------------------
-- Validation rules (language.md section 5.4)

T.test("rules: required, and every other rule skips empty values", function()
    T.eq({ O.validateRules({ required = true }, "") }, { false, "required" })
    T.eq({ O.validateRules({ required = true }, O.null) }, { false, "required" })
    T.eq({ O.validateRules({ required = true }, O.array({})) }, { false, "required" })
    T.eq({ O.validateRules({ required = true }, {}) }, { false, "required" })
    T.eq({ O.validateRules({ required = true }, 0) }, { true })
    T.eq({ O.validateRules({ required = true }, false) }, { true })
    T.eq({ O.validateRules({ required = false, email = true, minLength = 3, min = 5, pattern = "^x$" }, "") }, { true })
    T.eq({ O.validateRules({ required = true, email = true }, "nope") }, { false, "email" })
    T.eq({ O.validateRules(nil, "x") }, { true })
    T.eq({ O.validateRules({}, "x") }, { true })
end)

T.test("rules: email, url, numeric, lengths, bounds", function()
    local function ok(rules, v) return (O.validateRules(rules, v)) end
    T.eq({ ok({ email = true }, "a@b.co"), ok({ email = true }, "a b@c.d"), ok({ email = true }, "a@b"), ok({ email = true }, "@b.co"), ok({ email = true }, "a@@b.co") },
        { true, false, false, false, false })
    T.eq({ ok({ url = true }, "https://openui.com/x"), ok({ url = true }, "openui.com"), ok({ url = true }, "mailto:a@b.co"), ok({ url = true }, "ftp://host"), ok({ url = true }, "http:// space.com") },
        { true, false, false, true, false })
    T.eq({ ok({ numeric = true }, "12abc"), ok({ numeric = true }, "abc"), ok({ numeric = true }, 3), ok({ numeric = true }, " -.5"), ok({ numeric = true }, "   "), ok({ numeric = true }, 0 / 0), ok({ numeric = true }, "+") },
        { true, false, true, true, false, false, false })
    T.eq({ ok({ minLength = 3 }, "ab"), ok({ minLength = 3 }, "abc"), ok({ minLength = 2 }, "\195\169\195\169"), ok({ maxLength = 3 }, "abcd"), ok({ maxLength = 3 }, O.array({ 1, 2, 3 })), ok({ maxLength = 2 }, O.array({ 1, 2, 3 })) },
        { false, true, true, false, true, false })
    T.eq({ ok({ min = 5 }, 4), ok({ min = 5 }, "5"), ok({ max = 5 }, 5), ok({ max = 5 }, 5.1), ok({ min = 1, max = 3 }, 2) },
        { false, true, true, false, true })
end)

T.test("rules: pattern is a real regular expression", function()
    local function m(pattern, text) return (O.Regex.test(pattern, text)) end
    T.eq({ m("^[A-Z]{2}\\d{3}$", "AB123"), m("^[A-Z]{2}\\d{3}$", "ab123"), m("^[A-Z]{2}\\d{3}$", "AB1234") }, { true, false, false })
    T.eq({ m("b+", "aabbb"), m("^b+", "aabbb"), m("a|b|c", "xxc"), m("^(ab|cd)+$", "abcdab"), m("^(ab|cd)+$", "abc") }, { true, false, true, true, false })
    T.eq({ m("^a.c$", "abc"), m("^a.c$", "a\nc"), m("^a\\.c$", "abc"), m("^a\\.c$", "a.c"), m("^\\w+\\s\\w+$", "hello world"), m("^\\S+$", "a b") }, { true, false, false, true, true, false })
    T.eq({ m("^[^0-9]+$", "abc"), m("^[^0-9]+$", "ab1"), m("^[a-c\\-x]+$", "a-x"), m("^[\\]a]+$", "]a"), m("^[\\d\\s]+$", "1 2"), m("^[]a]+$", "]a") }, { true, false, true, true, true, true })
    T.eq({ m("^a{2,3}$", "a"), m("^a{2,3}$", "aa"), m("^a{2,3}$", "aaaa"), m("^a{2,}$", "aaaaa"), m("^a{,2}$", "a{,2}"), m("^colou?r$", "color"), m("^a*?b$", "aaab"), m("^(?:a|b)*$", "") },
        { false, true, false, true, true, true, true, true })
    T.eq({ m("\\bcat\\b", "a cat sat"), m("\\bcat\\b", "concat"), m("^(?=.*\\d)(?!.*x)\\w+$", "abc1"), m("^(?=.*\\d)(?!.*x)\\w+$", "abx1"), m("^\\u0041\\x42$", "AB") },
        { true, false, true, false, true })
    T.eq({ m("^\195\169+$", "\195\169\195\169"), m("^.$", "\226\130\172"), m("^[\195\160-\195\188]$", "\195\169") }, { true, true, true }, "patterns work on code points")
    T.eq({ m("(a", "a"), m("a)", "a"), m("*a", "a"), m("[a", "a"), m("(a)\\1", "aa"), m("(?<=a)b", "ab") }, { nil, nil, nil, nil, nil, nil }, "unsupported patterns are reported, not guessed")
    T.eq(m("^(a+)+$", string.rep("a", 40) .. "b"), nil, "catastrophic backtracking stops at the budget")
    T.eq((O.validateRules({ pattern = "^(a+)+$" }, string.rep("a", 40) .. "b")), true, "a pattern that cannot be decided does not block the field")
    T.eq({ O.validateRules({ pattern = "^\\d+$" }, 123) }, { true })
    T.eq({ O.validateRules({ pattern = "^\\d+$" }, "12a") }, { false, "pattern" })
end)
