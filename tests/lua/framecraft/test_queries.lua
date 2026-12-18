-- groups: openui,library,framecraft,testing
-- Query statements: checked against the library's tools, run by the renderer through the data
-- source, refreshed when the data source says so (docs/contracts.md sections 4 and 5.2).
local _, ns, T = ...
local OpenUI, FC = ns.OpenUI, ns.FrameCraft
local MockToolkit, MockData = ns.Testing.MockToolkit, ns.Testing.MockData

-- The shipped library plus two tools, so these tests do not depend on the catalog.
local function library()
    local lib = {}
    for key, value in pairs(ns.FrameCraftLibrary) do lib[key] = value end
    lib.tools = {
        professions = { name = "professions", args = {} },
        items = { name = "items", args = {
            { name = "itemIds", required = true,
              schema = { kind = "array", items = { kind = "number" } } },
        } },
    }
    return lib
end

local SOURCE = table.concat({
    'root = Panel("Professions", [list])',
    'profs = Query("professions", {}, {rows: []})',
    'list = Column(@Each(profs.rows, "p", ProgressBar(p.name, p.level, p.max)))',
    '',
}, "\n")

local function barLabels(result)
    local labels = {}
    local column = result.root.props.children[1]
    local bars = column.props.children
    for i = 1, #bars do labels[i] = bars[i].props.label end
    return labels
end

T.test("a session without a query runner reads the defaults and lists nothing to run", function()
    local session = OpenUI.new({ library = library() })
    session:append(SOURCE)
    session:finish()
    local result = session:getResult()
    T.eq(#result.errors, 0)
    T.eq(#result.root.props.children[1].props.children, 0)
    T.eq(#result.queries, 1)                -- listed: the library declares tools
    T.eq(result.queries[1].tool, "professions")
    T.eq(#result.unsupported, 0)
    session:setQueryResult("profs", OpenUI.fromLua({ rows = { { name = "Mining" } } }))
    T.eq(#session:getResult().root.props.children[1].props.children, 0)  -- ignored
end)

T.test("a query result replaces the defaults", function()
    local session = OpenUI.new({ library = library(), queries = true })
    session:append(SOURCE)
    session:finish()
    session:setQueryResult("profs", OpenUI.fromLua({ rows = {
        { name = "Blacksmithing", level = 198, max = 225 },
        { name = "Mining", level = 227, max = 300 },
    } }))
    local result = session:getResult()
    T.eq(#result.errors, 0)
    T.eq(barLabels(result), { "Blacksmithing", "Mining" })
    session:setQueryResult("profs", nil)
    T.eq(barLabels(session:getResult()), {})
end)

T.test("queries are listed only once the stream has ended", function()
    local session = OpenUI.new({ library = library(), queries = true })
    session:append(SOURCE)
    T.eq(#session:getResult().queries, 0)
    session:finish()
    T.eq(#session:getResult().queries, 1)
end)

T.test("an unknown query is an error that blocks deployment", function()
    local result = OpenUI.parse(table.concat({
        'root = Panel("X", [Column(@Each(data.rows, "r", Text(r.name)))])',
        'data = Query("talents", {}, {rows: []})',
    }, "\n"), library())
    T.eq(#result.errors, 1)
    T.eq(result.errors[1].code, "tool-not-found")
    T.eq(result.errors[1].statementId, "data")
    T.ok(string.find(result.errors[1].hint, "professions", 1, true) ~= nil)
    T.eq(FC.isDeployable(result), false)
    T.eq(#result.queries, 0)
end)

T.test("query arguments are checked against the tool", function()
    local function codes(args)
        local result = OpenUI.parse('root = Panel("X", [Text("a")])\ndata = Query("items", ' .. args
            .. ', {rows: []})', library())
        local out = {}
        for i = 1, #result.errors do out[i] = result.errors[i].code end
        return out, result
    end
    T.eq(codes("{}"), { "missing-required" })
    T.eq(codes('{itemIds: "2770"}'), { "type-mismatch" })
    T.eq(codes("{itemIds: [2770], bank: true}"), { "unknown-prop" })
    T.eq(codes("[2770]"), { "type-mismatch" })
    local ok, result = codes("{itemIds: [2770, 2771]}")
    T.eq(ok, {})
    T.eq(result.queries[1].args.itemIds, OpenUI.array({ 2770, 2771 }))
end)

T.test("a library without tools keeps queries unsupported", function()
    local lib = library()
    lib.tools = nil
    local result = OpenUI.parse(SOURCE, lib)
    T.eq(result.queries, nil)
    T.eq(#result.unsupported, 1)
end)

T.test("live data too large for the node limit is cut instead of blanking the panel", function()
    local session = OpenUI.new({ library = library(), queries = true,
        limits = { maxNodes = 40 } })
    session:append(SOURCE)
    session:finish()
    local rows = {}
    for i = 1, 100 do rows[i] = { name = "Row " .. i, level = i, max = 100 } end
    session:setQueryResult("profs", OpenUI.fromLua({ rows = rows }))
    local result = session:getResult()
    T.eq(result.fatal, false)
    local labels = barLabels(result)
    T.ok(#labels > 0 and #labels < 40)
    T.eq(result.errors[#result.errors].code, "data-truncated")
    T.eq(FC.isDeployable(result), true)   -- a warning only
    -- Smaller data afterwards renders in full: the overflow was not sticky.
    session:setQueryResult("profs", OpenUI.fromLua({ rows = { rows[1], rows[2] } }))
    T.eq(barLabels(session:getResult()), { "Row 1", "Row 2" })
end)

T.test("a program too large without any data stays a fatal limit error", function()
    local session = OpenUI.new({ library = library(), queries = true,
        limits = { maxNodes = 1 } })
    session:append(SOURCE)
    session:finish()
    T.eq(session:getResult().fatal, true)
    session:setQueryResult("profs", OpenUI.fromLua({ rows = { { name = "A", level = 1, max = 2 } } }))
    local result = session:getResult()
    T.eq(result.fatal, true)
    T.eq(result.errors[#result.errors].code, "limit-exceeded")
    for i = 1, #result.errors do T.ok(result.errors[i].code ~= "data-truncated") end
end)

T.test("fromLua turns host tables into OpenUI values", function()
    local v = OpenUI.fromLua({ rows = {}, n = 3, name = "x", list = { 1, 2 }, bad = function() end })
    T.ok(OpenUI.isArray(v.rows))
    T.ok(OpenUI.isArray(v.list))
    T.eq(v.n, 3)
    T.eq(v.bad, OpenUI.null)
    T.eq(OpenUI.fromLua(nil), OpenUI.null)
    T.eq(OpenUI.fromLua(0 / 0), OpenUI.null)
end)

-- renderer ---------------------------------------------------------------------------------

local function setup(queries)
    local toolkit = MockToolkit.new()
    local data = MockData.new({})
    data.queries = queries
    local last
    local panel = FC.Renderer.new({
        panelId = "p1", title = "Preview", toolkit = toolkit, data = data, store = {},
        library = library(),
        onDiagnostics = function(result) last = result end,
    })
    return panel, toolkit, data, function() return last end
end

local function shownBars(toolkit)
    local labels = {}
    for _, w in pairs(toolkit.widgets) do
        if w.kind == "text" and w.props.text and string.find(w.props.text, "^[A-Z][a-z]+$") then
            labels[#labels + 1] = w.props.text
        end
    end
    table.sort(labels)
    return labels
end

T.test("the renderer runs a query after finish and draws its rows", function()
    local panel, toolkit, data = setup({
        professions = { rows = { { name = "Mining", level = 227, max = 300 } } },
    })
    panel:append(SOURCE)
    T.eq(data.runs, nil)                    -- never while streaming
    panel:finish()
    toolkit:frame()
    T.eq(data.runs.professions, 1)
    T.eq(data.active, 1)                    -- one watcher
    T.eq(shownBars(toolkit), { "Mining" })
end)

T.test("a watcher firing runs the query again on the next frame, once", function()
    local panel, toolkit, data = setup({ professions = { rows = {} } })
    panel:setSource(SOURCE)
    toolkit:frame()
    T.eq(shownBars(toolkit), {})
    data:setQuery("professions", { rows = { { name = "Herbalism", level = 1, max = 75 } } })
    data:setQuery("professions", { rows = { { name = "Herbalism", level = 2, max = 75 } } })
    T.eq(data.runs.professions, 1)          -- coalesced until the frame
    toolkit:frame()
    toolkit:frame()
    T.eq(data.runs.professions, 2)
    T.eq(shownBars(toolkit), { "Herbalism" })
end)

T.test("an unchanged result does not repaint", function()
    local panel, toolkit, data = setup({ professions = { rows = { { name = "Mining", level = 1, max = 75 } } } })
    panel:setSource(SOURCE)
    toolkit:frame()
    toolkit:clearLog()
    data:setQuery("professions", { rows = { { name = "Mining", level = 1, max = 75 } } })
    toolkit:frame()
    toolkit:frame()
    T.eq(toolkit:ops("setProps"), 0)
end)

T.test("an unknown result (nil) keeps the defaults; a failing query does not break the panel", function()
    local panel, toolkit, data, last = setup({ professions = function() error("boom") end })
    panel:setSource(SOURCE)
    toolkit:frame()
    T.eq(last().fatal, false)
    T.eq(shownBars(toolkit), {})
    T.eq(data.runs.professions, 1)
end)

T.test("destroy stops the watchers", function()
    local panel, toolkit, data = setup({ professions = { rows = {} } })
    panel:setSource(SOURCE)
    toolkit:frame()
    T.eq(data.active, 1)
    panel:destroy()
    T.eq(data.active, 0)
end)

T.test("a data source without query support leaves queries on their defaults", function()
    local toolkit = MockToolkit.new()
    local data = { get = function() return nil end, subscribe = function() return 1 end,
        unsubscribe = function() end }
    local panel = FC.Renderer.new({ panelId = "p", title = "t", toolkit = toolkit, data = data,
        store = {}, library = library() })
    local result = panel:setSource(SOURCE)
    toolkit:frame()
    T.eq(result.fatal, false)
    T.eq(#result.root.props.children[1].props.children, 0)
end)
