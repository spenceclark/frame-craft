-- groups: openui
-- Streaming properties (language.md section 4, docs/spec.md section 10): any chunking of a program
-- gives the batch result, and nodes that are already on screen keep their path.
local _, ns, T = ...
local O = ns.OpenUI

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
    id = "test", version = "1.0.0", root = "Panel",
    componentOrder = { "Panel", "Row", "Column", "Text", "Tag", "Metric", "ItemTracker", "Checklist", "GoldBalance", "BagCapacity", "Table" },
    components = {
        Panel = { name = "Panel", props = { P("title", true, S("string", { maxLength = 80 })), P("children", true, children), P("width", false, S("number", { minimum = 160, maximum = 600 })) } },
        Row = { name = "Row", props = { P("children", true, children), P("gap", false, S("number")) } },
        Column = { name = "Column", props = { P("children", true, children), P("gap", false, S("number")) } },
        Text = { name = "Text", props = { P("content", true, S("string")), P("size", false, S("number")), P("color", false, S("string")) } },
        Tag = { name = "Tag", props = { P("text", true, S("string")), P("color", false, S("string", { enum = { "gray", "green", "red" } })) } },
        Metric = { name = "Metric", props = { P("label", true, S("string")), P("value", true, S("number")) } },
        ItemTracker = { name = "ItemTracker", props = { P("itemId", true, S("number", { integer = true })), P("goal", true, S("number")) } },
        Checklist = { name = "Checklist", props = { P("title", true, S("string")), P("items", true, S("array", { items = S("string") })) } },
        GoldBalance = { name = "GoldBalance", props = { P("label", false, S("string")) } },
        BagCapacity = { name = "BagCapacity", props = { P("label", false, S("string")) } },
        Table = { name = "Table", props = { P("rows", true, S("array")) } },
    },
    functions = { Upper = { params = { P("text", true, S("string")) }, returns = S("string") } },
    actions = {},
}
local functions = { Upper = function(args) return string.upper(args.text) end }

local README_PROGRAM = table.concat({
    'root = Panel("Gathering dashboard", [overview, materials, goals], 320)',
    "overview = Row([gold, bags])",
    'gold = GoldBalance("Gold")',
    'bags = BagCapacity("Bags")',
    "materials = Column([heading, ore, stone])",
    'heading = Text("Materials", 16)',
    "ore = ItemTracker(3858, 50)",
    "stone = ItemTracker(7912, 20)",
    'goals = Checklist("Tonight", ["Visit trainer", "Gather materials", "Check mail"])',
    "",
}, "\n")

-- Multi-byte text, escapes, comments, a multi-line call, a multi-line ternary, CRLF, a duplicate
-- name, an inline component, a state declaration and expressions.
local MIXED_PROGRAM = table.concat({
    "// header comment",
    "$mode = 2 # trailing comment",
    'root = Panel("Caf\195\169 \226\130\172 \240\159\152\128 \\"quoted\\" \\u00e9\\n", [',
    "  intro,",
    '  Text("a // not a comment", 12.5e0, \'it\\\'s\'),',
    "  pick, table",
    "], 3e2)\r",
    'intro = Text("first")',
    "pick = $mode > 1",
    '  ? Tag("many", "green")',
    '  : Tag("one")',
    'intro = Text("second " + @Upper("x") + (1 + 2 * 3))',
    "table = Table([{name: \"a\", n: -1}, [1 -2, 3], null, {\"k k\": true}])",
    "",
}, "\n")

-- Errors of every recovery kind, an orphan, an unresolved name and a cycle.
local BROKEN_PROGRAM = table.concat({
    'root = Panel("Broken", [a, b, c, d, missing, Chart(1), "text", loop], 50)',
    'a = Text("ok", "big")',
    "b = Metric(\"m\")",
    "c = Tag(\"t\", \"purple\")",
    "d = Text(null)",
    "loop = Column([loop, Text(\"in loop\", 1, \"red\", \"extra\")])",
    "orphan = Text(@Nope(1))",
    "bad = ",
    "",
}, "\n")

local FENCED_PROGRAM = table.concat({
    "Here is the panel:",
    "```openui",
    'root = Panel("Fenced", [t])',
    't = Text("use ``` here")',
    "```",
    "Enjoy.",
}, "\n")

local PROGRAMS = {
    readme = README_PROGRAM,
    mixed = MIXED_PROGRAM,
    broken = BROKEN_PROGRAM,
    fenced = FENCED_PROGRAM,
    truncated = 'root = Panel("Cut off", [Text("a\\',
    noNewline = 'root = Panel("x", [t])\nt = Text("last line without newline")',
}

local function batch(source)
    return O.parse(source, lib, { functions = functions })
end

local function stream(chunks)
    local session = O.new({ library = lib, functions = functions })
    for i = 1, #chunks do session:append(chunks[i]) end
    session:finish()
    return session:getResult()
end

local function splitAt(source, cuts)
    local chunks, from = {}, 1
    for i = 1, #cuts do
        chunks[#chunks + 1] = source:sub(from, cuts[i])
        from = cuts[i] + 1
    end
    chunks[#chunks + 1] = source:sub(from)
    return chunks
end

-- Park-Miller generator: deterministic on every Lua version.
local function rng(seed)
    local state = seed
    return function(n)
        state = (state * 16807) % 2147483647
        return state % n + 1
    end
end

local function describeCuts(cuts)
    local parts = {}
    for i = 1, #cuts do parts[i] = O.util.formatNumber(cuts[i]) end
    return table.concat(parts, ",")
end

for name, source in pairs(PROGRAMS) do
    T.test("batch result is sane: " .. name, function()
        local result = batch(source)
        T.ok(result.finished)
        T.ok(result.root ~= nil, "the program renders")
        T.eq(result.root.type, "Panel")
    end)

    T.test("every two-chunk split equals batch: " .. name, function()
        local expected = batch(source)
        for cut = 1, #source - 1 do
            local got = stream(splitAt(source, { cut }))
            if not T.deepEqual(got, expected) then
                T.eq(O.summarize(got), O.summarize(expected), "split at byte " .. O.util.formatNumber(cut))
                T.fail("results differ outside the summary (paths, positions) at byte " .. O.util.formatNumber(cut))
            end
        end
    end)

    T.test("one byte per chunk equals batch: " .. name, function()
        local chunks = {}
        for i = 1, #source do chunks[i] = source:sub(i, i) end
        T.eq(stream(chunks), batch(source))
    end)

    T.test("random partitions equal batch: " .. name, function()
        local expected = batch(source)
        local random = rng(#source * 31 + 7)
        for _ = 1, 40 do
            local cuts, at = {}, 0
            while true do
                at = at + random(23)
                if at >= #source then break end
                cuts[#cuts + 1] = at
            end
            local got = stream(splitAt(source, cuts))
            if not T.deepEqual(got, expected) then
                T.eq(O.summarize(got), O.summarize(expected), "cuts " .. describeCuts(cuts))
                T.fail("results differ outside the summary at cuts " .. describeCuts(cuts))
            end
        end
    end)
end

local function collectNodes(value, into, depth)
    if type(value) ~= "table" or value == O.null or depth > 50 then return end
    if O.isNode(value) then
        T.ok(into[value.path] == nil, "duplicate path " .. value.path)
        into[value.path] = value
        for _, prop in pairs(value.props) do collectNodes(prop, into, depth + 1) end
    elseif O.isArray(value) then
        for i = 1, #value do collectNodes(value[i], into, depth + 1) end
    end
end

local function nodesOf(result)
    local nodes = {}
    if result.root then collectNodes(result.root, nodes, 0) end
    return nodes
end

T.test("paths are unique and stable while the spec example streams byte by byte", function()
    local session = O.new({ library = lib })
    local seen = {}     -- path -> type, for every node that has been on screen
    local firstRender = nil
    for i = 1, #README_PROGRAM do
        session:append(README_PROGRAM:sub(i, i))
        local result = session:getResult()
        T.eq(#result.errors, 0, "no errors while streaming at byte " .. O.util.formatNumber(i))
        local nodes = nodesOf(result)
        for path, kind in pairs(seen) do
            T.ok(nodes[path] ~= nil, "node " .. path .. " vanished at byte " .. O.util.formatNumber(i))
            T.eq(nodes[path].type, kind, "node " .. path .. " changed type")
        end
        for path, node in pairs(nodes) do seen[path] = node.type end
        if result.root and not firstRender then firstRender = i end
    end
    session:finish()
    local final = nodesOf(session:getResult())
    for path, kind in pairs(seen) do
        T.eq(final[path] and final[path].type, kind, "node " .. path .. " after finish")
    end
    T.ok(firstRender and firstRender < #README_PROGRAM / 4, "the panel renders long before the stream ends")
    T.eq(final["root/children:2/children:3"].statementId, "stone")
end)

T.test("a forward reference resolving later does not move its siblings", function()
    local session = O.new({ library = lib })
    session:append('root = Panel("p", [first, second, third])\nthird = Text("3")\n')
    local before = nodesOf(session:getResult())
    T.eq(before["root/children:3"].props.content, "3")
    T.eq(session:getResult().unresolved, { "first", "second" })
    session:append('first = Text("1")\n')
    local after = nodesOf(session:getResult())
    T.eq(after["root/children:3"].props.content, "3")
    T.eq(after["root/children:1"].props.content, "1")
    T.eq(session:getResult().unresolved, { "second" })
end)

T.test("a statement used twice yields two nodes with one statementId and two paths", function()
    local result = batch('root = Panel("p", [t, t])\nt = Text("twice")\n')
    local kids = result.root.props.children
    T.eq(#kids, 2)
    T.eq(kids[1].statementId, "t")
    T.eq(kids[2].statementId, "t")
    T.ok(kids[1].path ~= kids[2].path)
    T.ok(kids[1] ~= kids[2], "the two nodes are separate tables")
end)

T.test("completed statements are produced once; the pending tail never overwrites them", function()
    local session = O.new({ library = lib })
    session:append('root = Panel("p", [t])\nt = Text("first")\nt = Text("sec')
    local result = session:getResult()
    T.eq(result.root.props.children[1].props.content, "first")
    T.eq(result.incomplete, true)
    T.eq(result.finished, false)
    session:finish()
    result = session:getResult()
    T.eq(result.root.props.children[1].props.content, "sec", "at stream end the redefinition wins")
    T.eq(result.incomplete, true)
    T.eq(result.finished, true)
end)

T.test("the pending tail renders with implicit closing and reports no errors", function()
    local session = O.new({ library = lib })
    session:append('root = Panel("Dash", [a, Text("par')
    local result = session:getResult()
    T.eq(result.incomplete, true)
    T.eq(#result.errors, 0)
    T.eq(result.root.props.title, "Dash")
    T.eq(#result.root.props.children, 1)
    T.eq(result.root.props.children[1].props.content, "par")
    T.eq(result.root.props.children[1].path, "root/children:2")
    T.eq(result.unresolved, { "a" })
    -- A pending component that cannot be valid yet is left out silently.
    session:append('tial"), Metric("m"')
    result = session:getResult()
    T.eq(#result.errors, 0)
    T.eq(#result.root.props.children, 1)
    T.eq(result.root.props.children[1].props.content, "partial")
end)

T.test("a chunk boundary inside a UTF-8 sequence never yields half a character", function()
    local source = 'root = Panel("p", [Text("\226\130\172\240\159\152\128")])'
    local start = source:find("\226", 1, true)
    for cut = start, start + 6 do
        local session = O.new({ library = lib })
        session:append(source:sub(1, cut))
        local kids = session:getResult().root.props.children
        local content = kids[1] and kids[1].props.content or ""
        T.ok(content == "" or content == "\226\130\172" or content == "\226\130\172\240\159\152\128",
            "partial character at cut " .. O.util.formatNumber(cut))
        session:append(source:sub(cut + 1))
        session:finish()
        T.eq(session:getResult().root.props.children[1].props.content, "\226\130\172\240\159\152\128")
    end
end)

T.test("a multi-line ternary does not complete before its branches arrive", function()
    local session = O.new({ library = lib })
    session:append('$n = 0\nroot = Panel("p", [Text(s)])\ns = $n > 0\n')
    -- The next line may still start with "?": the statement is pending, not completed.
    T.eq(session:getResult().statements, { "$n", "root", "s" })
    session:append('  ? "some"\n')
    session:append('  : "none"\n')
    session:finish()
    T.eq(session:getResult().root.props.children[1].props.content, "none")
end)

T.test("prose before a late fence is discarded and the program is parsed again", function()
    local session = O.new({ library = lib })
    session:append("total = 5\n")
    session:append("more prose\n")
    T.eq(session:getResult().statements, { "total" })
    session:append('```openui\nroot = Panel("p", [])\n')
    T.eq(session:getResult().statements, { "root" })
    session:append("```\nEnjoy = prose")
    session:finish()
    local result = session:getResult()
    T.eq(result.statements, { "root" })
    T.eq(result.root.type, "Panel")
    T.eq(#result.errors, 0)
end)

T.test("onUpdate fires when the result changes and not for empty chunks", function()
    local updates = 0
    local last = nil
    local session = O.new({ library = lib, onUpdate = function(result)
        updates = updates + 1
        last = result
    end })
    session:append('root = Panel("p", [')
    T.eq(updates, 1)
    T.eq(last.root.type, "Panel")
    session:append("")
    T.eq(updates, 1)
    session:append("   ")
    T.eq(updates, 1, "whitespace inside brackets changes nothing")
    session:append('Text("a")])\n')
    T.eq(updates, 2)
    session:finish()
    T.eq(updates, 3)
    T.eq(last.finished, true)
    T.ok(last == session:getResult(), "getResult returns the result onUpdate saw")
end)

T.test("chunks after finish start a new stream", function()
    local session = O.new({ library = lib })
    session:append('root = Panel("one", [])')
    session:finish()
    T.eq(session:getResult().root.props.title, "one")
    session:append('root = Panel("two", [])')
    T.eq(session:getResult().finished, false)
    T.eq(session:getSource(), 'root = Panel("two", [])')
    session:finish()
    T.eq(session:getResult().root.props.title, "two")
end)

T.test("a huge pending statement is read again only as it grows, and the end result is exact", function()
    local items = {}
    for i = 1, 400 do items[i] = 'Text("row number ' .. O.util.formatNumber(i) .. '")' end
    local source = 'root = Panel("big", [' .. table.concat(items, ", ") .. '])\nlast = Text("after")\n'
    T.ok(#source > 8192)
    local expected = O.parse(source, lib, { limits = { maxNodes = 1000 } })
    T.eq(#expected.root.props.children, 400)
    local session = O.new({ library = lib, limits = { maxNodes = 1000 } })
    local updates, seen = 0, 0
    session.onUpdate = function() updates = updates + 1 end
    for i = 1, #source, 7 do
        session:append(source:sub(i, i + 6))
        local partial = session:getResult()
        T.eq(partial.errors, {})
        if partial.root then
            local count = #partial.root.props.children
            T.ok(count >= seen, "children never disappear")
            seen = count
        end
    end
    T.ok(seen > 300, "the display follows the stream closely")
    -- The first 4096 bytes update on every chunk (585 chunks); the other 900 chunks cause a handful.
    T.ok(updates < 650, "evaluations stay far below the chunk count: " .. O.util.formatNumber(updates))
    session:finish()
    T.eq(session:getResult(), expected)
    T.eq(session:getSource(), source)
end)
