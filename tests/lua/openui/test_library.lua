-- groups: openui,library,framecraft
-- The runtime against the generated FrameCraft library (lua/generated/Library.lua), the way the
-- addon uses it: docs/spec.md section 6 parses cleanly, batch and streamed.
local _, ns, T = ...
local O = ns.OpenUI
local lib = ns.FrameCraftLibrary

local EXAMPLE = table.concat({
    'root = Panel("Gathering dashboard", [overview, materials, goals], 320)',
    "overview = Row([gold, bagSpace])",
    'gold = Text("Gold: " + @Money(money.copper), 12, "gold")',
    'bagSpace = ProgressBar("Bags", bags.used, bags.total)',
    "materials = Column([heading, ore, stone])",
    'heading = Text("Materials", 16)',
    'ore = ProgressBar("Mithril Ore", 12, 50)',
    'stone = ProgressBar("Solid Stone", 3, 20)',
    'goals = Checklist("Tonight", ["Visit trainer", "Gather materials", "Check mail"])',
    'money = Query("money", {}, {copper: 0})',
    'bags = Query("bags", {}, {used: 0, free: 0, total: 1, rows: []})',
}, "\n")

local FUNCTIONS = ns.FrameCraft.Functions

T.test("the generated library has the normalized shape", function()
    T.eq(type(lib), "table")
    T.eq(type(lib.root), "string")
    T.ok(lib.components[lib.root] ~= nil)
    for i = 1, #lib.componentOrder do
        local component = lib.components[lib.componentOrder[i]]
        T.ok(component ~= nil, lib.componentOrder[i])
        for j = 1, #component.props do
            T.eq(type(component.props[j].name), "string")
            T.eq(type(component.props[j].schema.kind), "string")
        end
    end
end)

T.test("the spec example parses without errors", function()
    local result = O.parse(EXAMPLE, lib, { functions = FUNCTIONS })
    T.eq(result.errors, {})
    T.eq(result.unresolved, {})
    T.eq(result.orphans, {})
    T.eq(result.fatal, false)
    T.eq(result.nodeCount, 9)
    T.eq(result.root.type, "Panel")
    T.eq(result.root.props.title, "Gathering dashboard")
    T.eq(result.root.props.width, 320)
    local kids = result.root.props.children
    T.eq({ kids[1].type, kids[2].type, kids[3].type }, { "Row", "Column", "Checklist" })
    T.eq(kids[2].props.children[2].props, { label = "Mithril Ore", value = 12, maximum = 50 })
    T.eq(kids[1].props.children[1].props.content, "Gold: 0c")
    T.eq(#result.queries, 2)
    T.eq(kids[3].props.items, { "Visit trainer", "Gather materials", "Check mail" })
    T.ok(O.isArray(kids[3].props.items))
end)

T.test("the spec example streams to the same result with no error at any point", function()
    local batch = O.parse(EXAMPLE, lib, { functions = FUNCTIONS })
    local session = O.new({ library = lib, functions = FUNCTIONS })
    for i = 1, #EXAMPLE do
        session:append(EXAMPLE:sub(i, i))
        local partial = session:getResult()
        T.eq(partial.errors, {}, "after byte " .. O.util.formatNumber(i))
        T.eq(partial.fatal, false)
    end
    session:finish()
    T.eq(session:getResult(), batch)
end)

T.test("defaults declared by the library are filled and are real arrays when lists", function()
    local result = O.parse('root = Panel("p", [Row([Text("a")]), Column([Text("b")]), Text("t")])', lib)
    T.eq(result.errors, {})
    T.eq(#result.root.props.children, 3)
    for _, child in ipairs(result.root.props.children) do
        for _, v in pairs(child.props) do
            if type(v) == "table" and v[1] ~= nil then T.ok(O.isArray(v)) end
        end
    end
end)

T.test("a model mistake gives a diagnostic that names the component and its signature", function()
    local result = O.parse('root = Panel("p", [ProgressBar("ore", "lots", 50), Text("ok")])', lib)
    T.eq(#result.root.props.children, 1)
    T.eq(#result.errors, 1)
    local err = result.errors[1]
    T.eq(err.code, "type-mismatch")
    T.eq(err.component, "ProgressBar")
    T.eq(err.statementId, "root")
    T.eq(err.path, "/value")
    T.ok(err.hint:find("ProgressBar(", 1, true), err.hint)
end)
