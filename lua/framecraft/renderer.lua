-- Renderer: an OpenUI session wired to a View (docs/contracts.md section 5).
--
--   local panel = FC.Renderer.new({ panelId = id, title = title, toolkit = tk, data = ds,
--                                   store = savedTable, onDiagnostics = function(result) end })
--   panel:append(chunk) ... panel:finish()      -- streaming
--   panel:setSource(source)                      -- deployed: one chunk plus finish
--   panel:destroy()
local _, ns = ...
local FC = ns.FrameCraft

local Renderer = {}
Renderer.__index = Renderer
FC.Renderer = Renderer

local DEFAULT_LIMITS = { maxSourceBytes = 65536, maxStatements = 256, maxNodes = 256, maxDepth = 24 }

function Renderer.new(opts)
    local OpenUI = ns.OpenUI
    if not OpenUI or type(OpenUI.new) ~= "function" then
        error("FrameCraft.Renderer needs the OpenUI runtime (lua/openui) to be loaded first")
    end
    local self = setmetatable({}, Renderer)
    self.onDiagnostics = opts.onDiagnostics
    self.view = FC.View.new({
        toolkit = opts.toolkit,
        data = opts.data,
        store = opts.store,
        panelId = opts.panelId,
        title = opts.title,
        onError = opts.onError,
    })
    self.session = OpenUI.new({
        library = opts.library or ns.FrameCraftLibrary,
        limits = opts.limits or DEFAULT_LIMITS,
        functions = opts.functions,
    })
    return self
end

local function sync(self, finished)
    local result = self.session:getResult()
    self.view:setTree(result and result.root or nil, finished)
    if self.onDiagnostics then self.onDiagnostics(result) end
    return result
end

function Renderer:append(chunk)
    self.session:append(chunk)
    return sync(self, false)
end

function Renderer:finish()
    self.session:finish()
    return sync(self, true)
end

function Renderer:setSource(source)
    self.session:append(source)
    self.session:finish()
    return sync(self, true)
end

function Renderer:getResult()
    return self.session:getResult()
end

-- Paint immediately instead of waiting for the toolkit's next frame.
function Renderer:flush()
    return self.view:flush()
end

function Renderer:destroy()
    self.view:destroy()
    if self.session.dispose then self.session:dispose() end
end
