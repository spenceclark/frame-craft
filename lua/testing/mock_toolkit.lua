-- A recording toolkit (docs/contracts.md section 5.1) for tests. Also the reference for what
-- a real toolkit must do: the game and the preview implement exactly these methods.
local _, ns = ...
ns.Testing = ns.Testing or {}

local MockToolkit = {}
MockToolkit.__index = MockToolkit
ns.Testing.MockToolkit = MockToolkit

function MockToolkit.new()
    local self = setmetatable({}, MockToolkit)
    self.log = {} -- every call, in order: { op, key, ... }
    self.roots = {}
    self.widgets = {} -- live widgets by key
    self.queue = {}
    self.created = 0
    self.released = 0
    return self
end

local function record(self, op, key, a, b, c, d)
    self.log[#self.log + 1] = { op = op, key = key, a = a, b = b, c = c, d = d }
end

function MockToolkit:createRoot(panelId)
    local root = { panelId = panelId, props = {}, alive = true }
    self.roots[#self.roots + 1] = root
    record(self, "createRoot", panelId)
    return root
end

function MockToolkit:setRootProps(root, props)
    root.props = props
    record(self, "setRootProps", root.panelId, props.title)
end

function MockToolkit:setRootSize(root, width, height)
    root.width, root.height = width, height
    record(self, "setRootSize", root.panelId, width, height)
end

function MockToolkit:destroyRoot(root)
    root.alive = false
    record(self, "destroyRoot", root.panelId)
end

function MockToolkit:create(root, kind, key)
    if not root or not root.alive then error("create on a dead root") end
    if self.widgets[key] then error("duplicate live widget key " .. key) end
    local widget = { root = root, kind = kind, key = key, props = {}, handlers = {}, alive = true }
    self.widgets[key] = widget
    self.created = self.created + 1
    record(self, "create", key, kind)
    return widget
end

function MockToolkit:setProps(widget, props)
    if not widget.alive then error("setProps on a released widget " .. widget.key) end
    widget.props = props
    widget.propSets = (widget.propSets or 0) + 1
    record(self, "setProps", widget.key)
end

function MockToolkit:setRect(widget, x, y, w, h)
    if not widget.alive then error("setRect on a released widget " .. widget.key) end
    widget.x, widget.y, widget.w, widget.h = x, y, w, h
    record(self, "setRect", widget.key, x, y, w, h)
end

function MockToolkit:on(widget, event, fn)
    widget.handlers[event] = fn
end

function MockToolkit:release(widget)
    if not widget.alive then error("double release of " .. widget.key) end
    widget.alive = false
    widget.handlers = {}
    self.widgets[widget.key] = nil
    self.released = self.released + 1
    record(self, "release", widget.key)
end

-- Fixed-pitch text metrics: every character is half the font size wide, lines are 1.25 tall.
function MockToolkit:measureText(text, size, maxWidth)
    local width = #tostring(text) * size * 0.5
    local lineHeight = math.floor(size * 1.25 + 0.5)
    if not maxWidth or width <= maxWidth or maxWidth <= 0 then return width, lineHeight end
    local lines = math.ceil(width / maxWidth)
    return maxWidth, lines * lineHeight
end

function MockToolkit:schedule(fn)
    self.queue[#self.queue + 1] = fn
end

-- Test helpers ------------------------------------------------------------------------------

-- Run scheduled callbacks (one "frame"). Returns how many ran.
function MockToolkit:frame()
    local queue = self.queue
    self.queue = {}
    for i = 1, #queue do queue[i]() end
    return #queue
end

function MockToolkit:fire(key, event, ...)
    local widget = self.widgets[key]
    if not widget then error("no live widget " .. tostring(key)) end
    local fn = widget.handlers[event]
    if not fn then error("no handler for " .. event .. " on " .. key) end
    return fn(...)
end

function MockToolkit:count()
    local n = 0
    for _ in pairs(self.widgets) do n = n + 1 end
    return n
end

function MockToolkit:keys()
    local keys = {}
    for key in pairs(self.widgets) do keys[#keys + 1] = key end
    table.sort(keys)
    return keys
end

function MockToolkit:clearLog()
    self.log = {}
end

function MockToolkit:ops(op)
    local n = 0
    for i = 1, #self.log do
        if self.log[i].op == op then n = n + 1 end
    end
    return n
end
