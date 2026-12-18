-- groups: openui,library,framecraft
-- load: studio/lua/files.txt
-- The functions the page calls (studio/lua/preview_session.lua), with a stub host.
-- The streaming tests need the OpenUI runtime (lua/openui) and the renderer (lua/framecraft).
local _, ns, T = ...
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
    function host.propsByKey(key)
        local id, found
        for i = 1, #host.log do
            local r = host.log[i]
            if r.op == "create" and r[3] == key then id = r.id end
            if id and r.id == id and string.sub(r.op, 1, 6) == "props." then found = r end
        end
        return found, id
    end
    ns.StudioHost = host
    return host
end

local function flush()
    local rounds = 0
    while Studio.pending() > 0 and rounds < 10 do
        Studio.tick()
        rounds = rounds + 1
    end
end

local PROGRAM = table.concat({
    'root = Panel("Gathering dashboard", [overview, ore, goals], 320)',
    'overview = Row([gold, bagSpace])',
    'gold = Text(@Money(money.copper), 12, "gold")',
    'bagSpace = ProgressBar("Bags", bags.used, bags.total)',
    'ore = Column(@Each(items.rows, "i", ProgressBar(i.name, i.count, 50, null, i.icon)))',
    'goals = Checklist("Tonight", ["Visit trainer", "Check mail"])',
    'money = Query("money", {}, {copper: 0})',
    'bags = Query("bags", {}, {used: 0, free: 0, total: 1, rows: []})',
    'items = Query("items", {itemIds: [3858]}, {rows: []})',
}, "\n") .. "\n"

T.test("ok and reason are exactly what FrameCraft.isDeployable says", function()
    local function result(overrides)
        local r = { root = {}, errors = {}, unresolved = {}, orphans = {}, finished = true,
            incomplete = false, fatal = false, nodeCount = 1 }
        for k, v in pairs(overrides or {}) do
            if v == "none" then r[k] = nil else r[k] = v end
        end
        return r
    end
    local cases = {
        result(),
        result({ finished = false }),
        result({ incomplete = true }),
        result({ fatal = true }),
        result({ root = "none" }),
        result({ unresolved = { "ore" } }),
        result({ errors = { { code = "unknown-component", message = "x" } } }),
        result({ errors = { { code = "x", message = "x", severity = "warning" } } }),
        result({ orphans = { "spare" } }),
    }
    local sawTrue, sawFalse = false, false
    for i = 1, #cases do
        local host = newHost()
        Studio.report(cases[i])
        local expectedOk, expectedReason = ns.FrameCraft.isDeployable(cases[i])
        local done = host.last("diag.end")
        T.eq(done[1], expectedOk, "case " .. i)
        T.eq(done[7], expectedReason, "case " .. i)
        if expectedOk then sawTrue = true else sawFalse = true end
    end
    T.ok(sawTrue and sawFalse)
    local host = newHost()
    Studio.report(nil)
    T.eq(host.last("diag.end")[1], false)
end)

T.test("report sends diagnostics as flat records", function()
    local host = newHost()
    Studio.report({
        root = {}, finished = true, incomplete = false, fatal = false, nodeCount = 4,
        errors = {
            { source = "parser", code = "missing-required", statementId = "ore", component = "ItemTracker",
              path = "/goal", message = "goal is required", hint = "add a goal", line = 3, col = 7 },
            { code = "excess-args", message = "too many", severity = "warning" },
        },
        unresolved = { "stone" }, orphans = { "spare" },
    })
    T.eq(host.log[1].op, "diag.begin")
    local errors = host.ops("diag.error")
    T.eq(#errors, 2)
    T.eq({ errors[1][1], errors[1][2], errors[1][3], errors[1][4], errors[1][5], errors[1][6], errors[1][7],
        errors[1][8], errors[1][9], errors[1][10] },
        { "error", "missing-required", "goal is required", "ore", "ItemTracker", "/goal", "add a goal", 3, 7, "parser" })
    T.eq({ errors[2][1], errors[2][2], errors[2][3] }, { "warning", "excess-args", "too many" })
    T.eq(errors[2][4], nil)
    T.eq(host.ops("diag.unresolved")[1][1], "stone")
    T.eq(host.ops("diag.orphan")[1][1], "spare")
    local done = host.last("diag.end")
    --            ok     finished incomplete fatal nodeCount hasRoot reason
    T.eq({ done[1], done[2], done[3], done[4], done[5], done[6], done[7] }, { false, true, false, false, 4, true, "errors" })
    T.eq(host.log[#host.log].op, "diag.end")
    for i = 1, #host.log do
        for j = 1, host.log[i].n do
            T.ok(type(host.log[i][j]) ~= "table" and type(host.log[i][j]) ~= "function")
        end
    end
end)

T.test("status reports what is loaded", function()
    local host = newHost()
    Studio.status()
    local s = host.last("status")
    T.eq(s[1], true, "OpenUI.new")
    T.eq(s[2], true, "library")
    T.eq(s[3], true, "renderer")
    T.eq(s[4], "framecraft")
    T.eq(type(s[5]), "string")
end)

T.test("describeMock lists the fixture and poke changes it", function()
    local host = newHost()
    Studio.resetMock()
    Studio.describeMock()
    T.ok(string.find(string.lower(host.last("mock.begin")[1]), "mock", 1, true))
    local values = host.ops("mock.value")
    T.eq({ values[1][1], values[1][3], values[1][4] }, { "money", "Money (copper)", 1234567 })
    T.eq({ values[2][1], values[2][4], values[2][5] }, { "bags", 37, 68 })
    T.eq({ values[3][1], values[3][2], values[3][3], values[3][4] }, { "item", 3858, "Mithril Ore", 23 })
    T.eq(host.log[#host.log].op, "mock.end")
    T.eq(Studio.poke("item", 3858, 24), true)
    host.log = {}
    Studio.describeMock()
    T.eq(host.ops("mock.value")[3][4], 24)
    Studio.resetMock()
end)

T.test("append and finish need a started session", function()
    newHost()
    Studio.stop()
    T.raises(function() Studio.append("root = ") end)
    T.raises(function() Studio.finish() end)
    T.eq(Studio.tick(), 0)
    T.eq(Studio.dispatch(1, "toggle", true), false)
end)

T.test("streaming: widgets are created before the last chunk and before finish", function()
    local host = newHost()
    Studio.resetMock()
    Studio.clearState("stream-test")
    Studio.start("stream-test", "Preview")
    local chunks, size = {}, 7
    for i = 1, #PROGRAM, size do chunks[#chunks + 1] = string.sub(PROGRAM, i, i + size - 1) end
    T.ok(#chunks > 10)
    local firstCreateAt
    local createdBefore = 0
    for i = 1, #chunks do
        Studio.append(chunks[i])
        flush()   -- the page runs a frame between network chunks
        local created = #host.ops("create")
        if created > 0 and not firstCreateAt then firstCreateAt = i end
        if i == #chunks - 1 then createdBefore = created end
    end
    T.ok(firstCreateAt, "no widget was created while streaming")
    T.ok(firstCreateAt < #chunks, "first widget only appeared with the last chunk")
    T.ok(createdBefore > 0)
    local beforeFinish = host.last("diag.end")
    T.eq(beforeFinish[2], false, "finished before finish()")
    T.eq(beforeFinish[1], false, "ok before finish()")
    T.eq(beforeFinish[7], "not-finished")
    Studio.finish()
    flush()
    local done = host.last("diag.end")
    T.eq({ done[1], done[2], done[3], done[4] }, { true, true, false, false })
    T.eq(#host.ops("diag.error"), 0)
    T.eq(#host.ops("render.error"), 0)
    T.eq(host.last("root.props")[1], "Gathering dashboard")
    T.eq(host.last("root.size")[1], 320)
    Studio.stop()
end)

T.test("the same program gives the same widgets whatever the chunking", function()
    local function run(size)
        local host = newHost()
        Studio.start("chunk-test", "Preview")
        for i = 1, #PROGRAM, size do
            Studio.append(string.sub(PROGRAM, i, i + size - 1))
            flush()
        end
        Studio.finish()
        flush()
        -- Live widgets by key with their last props.
        local live, order = {}, {}
        for i = 1, #host.log do
            local r = host.log[i]
            if r.op == "create" then
                live[r.id] = { key = r[3], kind = r[2] }
            elseif r.op == "release" then
                live[r.id] = nil
            elseif live[r.id] and (string.sub(r.op, 1, 6) == "props." or r.op == "rect") then
                local copy = { r.op }
                for j = 1, r.n do copy[j + 1] = r[j] == nil and "<nil>" or r[j] end
                live[r.id][r.op == "rect" and "rect" or "props"] = copy
            end
        end
        local out = {}
        for _, w in pairs(live) do
            out[w.key] = w
            order[#order + 1] = w.key
        end
        Studio.stop()
        return out, #order
    end
    local whole, wholeCount = run(#PROGRAM)
    T.ok(wholeCount >= 8)
    for _, size in ipairs({ 1, 3, 16 }) do
        local split, count = run(size)
        T.eq(count, wholeCount, "chunk size " .. size)
        T.eq(split, whole, "chunk size " .. size)
    end
end)

T.test("page events reach the program: toggle and mock data pokes", function()
    local host = newHost()
    Studio.resetMock()
    Studio.clearState("events-test")
    Studio.start("events-test", "Preview")
    Studio.append(PROGRAM)
    Studio.finish()
    flush()
    -- Find the check widget for "Check mail" and the text widget that shows the money.
    local checkId, moneyId
    for i = 1, #host.log do
        local r = host.log[i]
        if r.op == "props.check" and r[1] == "Check mail" then checkId = r.id end
        if r.op == "props.text" and r[1] == "123g 45s 67c" then moneyId = r.id end
    end
    T.ok(checkId, "no check widget")
    T.ok(moneyId, "no money text")
    T.eq(#host.ops("on") >= 2, true)

    T.eq(Studio.dispatch(checkId, "toggle", true), true)
    flush()
    local last
    for i = 1, #host.log do
        if host.log[i].op == "props.check" and host.log[i].id == checkId then last = host.log[i] end
    end
    T.eq(last[2], true)

    local created = #host.ops("create")
    T.eq(Studio.poke("money", nil, 50000), true)
    flush()
    for i = 1, #host.log do
        if host.log[i].op == "props.text" and host.log[i].id == moneyId then last = host.log[i] end
    end
    T.eq(last[1], "5g 0s 0c")
    T.eq(#host.ops("create"), created)

    -- A new run under the same panel id keeps the tick (local state is per panel id).
    Studio.start("events-test", "Preview")
    Studio.append(PROGRAM)
    Studio.finish()
    flush()
    for i = 1, #host.log do
        if host.log[i].op == "props.check" and host.log[i][1] == "Check mail" then last = host.log[i] end
    end
    T.eq(last[2], true)
    Studio.stop()
    T.eq(#host.ops("release"), #host.ops("create"))
    T.eq(#host.ops("warn"), 0)
    Studio.resetMock()
end)

T.test("an incomplete stream is reported, not rendered as valid", function()
    local host = newHost()
    Studio.start("partial-test", "Preview")
    Studio.append('root = Panel("Half", [a, b])\na = Text("one")\nb = Text("tw')
    flush()
    Studio.finish()
    flush()
    local done = host.last("diag.end")
    T.eq(done[1], false, "a truncated program must not be ok")
    Studio.stop()
end)
