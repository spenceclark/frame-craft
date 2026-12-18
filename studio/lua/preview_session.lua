-- Preview session: the functions the page calls. One live panel at a time.
--
-- The page only transports text and events:
--   Studio.start(panelId, title)   new Renderer with the preview toolkit and the mock data
--   Studio.append(chunk)           a stream delta, any boundary
--   Studio.finish()                end of stream
--   Studio.tick()                  next frame: run what the renderer scheduled
--   Studio.dispatch(id, event, v)  a widget event (toggle, click, change with a number)
--   Studio.poke(topic, arg, a, b)  change a mock value
-- Results go back as flat host commands:
--   status        0, openui, library, renderer, libraryId, libraryVersion, runtimeVersion, langVersion
--   diag.begin    0
--   diag.error    index, severity, code, message, statementId, component, path, hint, line, col, source
--   diag.unresolved  index, name
--   diag.orphan      index, name
--   diag.end      0, ok, finished, incomplete, fatal, nodeCount, hasRoot, reason
--                 ok and reason come from FrameCraft.isDeployable(result)
--   render.error  0, message
--   mock.begin    0, label
--   mock.value    index, topic, arg, name, a, b
--   mock.end      0
local _, ns = ...
local Studio = ns.Studio

local current = nil     -- { panel = Renderer, toolkit = PreviewToolkit, panelId = string }
local stores = {}       -- panelId -> local component state, kept while the page lives
local data = nil        -- the one MockData of this page

local function host()
    local h = ns.StudioHost
    if type(h) ~= "table" or type(h.send) ~= "function" then
        error("Studio preview: ns.StudioHost.send is not set", 0)
    end
    return h
end

local function mockData()
    if not data then data = Studio.MockData.new(Studio.MockCharacter) end
    return data
end

-- May this result be saved and deployed? The rule is FrameCraft.isDeployable in the renderer
-- core (docs/contracts.md section 5), the same function the server-side validator calls, so
-- the page's Save button and the server cannot disagree. Nothing is re-derived here.
local function deployable(result)
    local FC = ns.FrameCraft
    if type(FC) ~= "table" or type(FC.isDeployable) ~= "function" then
        return false, "no-rule"
    end
    local ok, reason = FC.isDeployable(result)
    if ok == true then return true, nil end
    return false, type(reason) == "string" and reason or "invalid"
end

local function str(value)
    if type(value) == "string" then return value end
    return nil
end

local function num(value)
    if type(value) == "number" and value == value then return value end
    return nil
end

-- Push the diagnostics of a result to the page as flat records.
function Studio.report(result)
    local h = host()
    h.send("diag.begin", 0)
    if type(result) ~= "table" then
        h.send("diag.end", 0, false, false, false, false, 0, false, "no-result")
        return
    end
    local errors = result.errors or {}
    for i = 1, #errors do
        local e = errors[i]
        h.send("diag.error", i, str(e.severity) or "error", str(e.code) or "error",
            str(e.message) or "", str(e.statementId), str(e.component), str(e.path), str(e.hint),
            num(e.line), num(e.col), str(e.source))
    end
    local unresolved = result.unresolved or {}
    for i = 1, #unresolved do h.send("diag.unresolved", i, tostring(unresolved[i])) end
    local orphans = result.orphans or {}
    for i = 1, #orphans do h.send("diag.orphan", i, tostring(orphans[i])) end
    local ok, reason = deployable(result)
    h.send("diag.end", 0, ok, result.finished == true,
        result.incomplete == true, result.fatal == true, num(result.nodeCount) or 0,
        result.root ~= nil, reason)
end

-- What is loaded in this VM. The page shows it and refuses to preview without a renderer.
function Studio.status()
    local OpenUI, FC, lib = ns.OpenUI, ns.FrameCraft, ns.FrameCraftLibrary
    host().send("status", 0,
        type(OpenUI) == "table" and type(OpenUI.new) == "function",
        type(lib) == "table",
        type(FC) == "table" and type(FC.Renderer) == "table",
        lib and str(lib.id), lib and str(lib.version),
        OpenUI and str(OpenUI.VERSION), OpenUI and str(OpenUI.LANG_VERSION))
end

function Studio.stop()
    local session = current
    current = nil
    if session then session.panel:destroy() end
end

function Studio.start(panelId, title)
    Studio.stop()
    local FC = ns.FrameCraft
    if type(FC) ~= "table" or type(FC.Renderer) ~= "table" then
        error("Studio preview: the renderer core (lua/framecraft) is not loaded", 0)
    end
    if type(panelId) ~= "string" or panelId == "" then panelId = "preview" end
    local h = host()
    local store = stores[panelId]
    if not store then
        store = {}
        stores[panelId] = store
    end
    local toolkit = Studio.PreviewToolkit.new(h, {
        readTimer = function(key) return mockData():timer(key) end,
        readUnit = function(key) return mockData():unit(key) end,
    })
    local panel = FC.Renderer.new({
        panelId = panelId,
        title = str(title) or "FrameCraft",
        library = ns.FrameCraftLibrary,
        toolkit = toolkit,
        data = mockData(),
        store = store,
        onDiagnostics = Studio.report,
        onError = function(message) h.send("render.error", 0, tostring(message)) end,
    })
    current = { panel = panel, toolkit = toolkit, panelId = panelId }
end

function Studio.append(chunk)
    if not current then error("Studio preview: append before start", 0) end
    current.panel:append(chunk)
end

function Studio.finish()
    if not current then error("Studio preview: finish before start", 0) end
    current.panel:finish()
end

-- Next frame. Returns how many scheduled callbacks ran.
function Studio.tick()
    if not current then return 0 end
    return current.toolkit:tick()
end

function Studio.pending()
    if not current then return 0 end
    return current.toolkit:pending()
end

function Studio.widgetCount()
    if not current then return 0 end
    return current.toolkit.widgetCount
end

function Studio.dispatch(id, event, value)
    if not current then return false end
    return current.toolkit:dispatch(id, event, value)
end

-- Forget the local state (checklist ticks) the preview keeps for a panel id.
function Studio.clearState(panelId)
    if type(panelId) ~= "string" or panelId == "" then panelId = "preview" end
    stores[panelId] = nil
end

---------------------------------------------------------------------------------------------
-- Mock data strip

function Studio.poke(topic, arg, a, b)
    return mockData():poke(topic, arg, a, b)
end

-- List the mock values so the page can build its controls without knowing the fixture.
function Studio.describeMock()
    local h, d = host(), mockData()
    h.send("mock.begin", 0, d.label)
    local index = 1
    h.send("mock.value", index, "money", nil, "Money (copper)", d.money)
    if d.bags then
        index = index + 1
        h.send("mock.value", index, "bags", nil, "Bag slots", d.bags.used, d.bags.total)
    end
    for i = 1, #d.itemOrder do
        local id = d.itemOrder[i]
        local item = d.items[id]
        index = index + 1
        h.send("mock.value", index, "item", id, item.name, item.count)
    end
    h.send("mock.end", 0)
end

-- Put every mock value back to the fixture, notifying whoever is subscribed.
function Studio.resetMock()
    local d, fixture = mockData(), Studio.MockCharacter
    d:poke("money", nil, fixture.money)
    d:poke("bags", nil, fixture.bags.used, fixture.bags.total)
    for i = 1, #d.itemOrder do
        local id = d.itemOrder[i]
        local original = fixture.items[id]
        d:poke("item", id, original and original.count or 0)
    end
end
