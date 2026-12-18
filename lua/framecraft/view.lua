-- The view: turns a program tree (docs/contracts.md section 4) into toolkit widgets.
--
-- One View owns one root window. Every flush walks the current tree, keeps one instance per
-- node path, asks each component to measure and paint itself, and then releases whatever was
-- not touched. Widgets are keyed by (node path, role), so a node that keeps its path keeps its
-- widgets: nothing is destroyed and recreated when a stream appends or a value changes.
local _, ns = ...
local FC = ns.FrameCraft
local Util = FC.Util
local Theme = FC.Theme

local View = {}
View.__index = View
FC.View = View

local WIDGET_KINDS = {
    text = true, bar = true, check = true, icon = true, rect = true, timer = true, unitbar = true,
    slider = true }

local function sameColor(a, b)
    if a == b then return true end
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    return a.r == b.r and a.g == b.g and a.b == b.b and a.a == b.a
end

local function sameProps(a, b)
    if a == nil or b == nil then return false end
    for k, v in pairs(a) do
        local other = b[k]
        if v ~= other and not (type(v) == "table" and sameColor(v, other)) then return false end
    end
    for k in pairs(b) do
        if a[k] == nil then return false end
    end
    return true
end

-- opts: toolkit, data, store (plain table), panelId, title, onError(message)
function View.new(opts)
    local self = setmetatable({}, View)
    self.toolkit = opts.toolkit
    self.data = opts.data
    self.store = opts.store or {}
    self.panelId = opts.panelId or "panel"
    self.title = opts.title or "FrameCraft"
    self.onError = opts.onError
    self.onState = opts.onState
    self.instances = {} -- path -> instance
    self.pass = 0
    self.rootNode = nil
    self.root = nil -- toolkit root handle
    self.rootTitle = nil
    self.rootWidth = nil
    self.rootHeight = nil
    self.scheduled = false
    self.destroyed = false
    self.finished = false
    self.widgetCount = 0
    self.kept = {}
    return self
end

-- Give the view a new tree. nil keeps the last good render (language.md 8.2, render-error).
function View:setTree(rootNode, finished)
    if self.destroyed then return end
    if rootNode ~= nil then self.rootNode = rootNode end
    if finished then self.finished = true end
    self:invalidate()
end

-- Ask for a repaint on the next frame. Many calls collapse into one flush.
function View:invalidate()
    if self.destroyed or self.scheduled then return end
    self.scheduled = true
    self.toolkit:schedule(function()
        self.scheduled = false
        self:flush()
    end)
end

-- Local persisted state for one component, keyed by statement name when it has one.
function View:state(inst)
    local components = self.store.components
    if type(components) ~= "table" then
        components = {}
        self.store.components = components
    end
    local key = inst.stateKey
    local state = components[key]
    if type(state) ~= "table" then
        state = {}
        components[key] = state
    end
    return state
end

-- A component changed a state variable ($name): the host re-evaluates the program.
function View:setState(name, value)
    if self.destroyed then return end
    if self.onState then self.onState(name, value) else self:invalidate() end
end

-- Keep the saved state of a node that is not drawn this pass (a hidden tab page) and of every
-- component inside it, so pruning after the program is complete does not drop it.
function View:keepState(node, depth)
    depth = depth or 0
    if depth > 32 or not Util.isNode(node) then return end
    local kept = self.kept
    kept[node.statementId or node.path] = true
    local props = node.props
    if type(props) ~= "table" then return end
    for _, value in pairs(props) do
        if Util.isNode(value) then
            self:keepState(value, depth + 1)
        elseif type(value) == "table" then
            for i = 1, #value do self:keepState(value[i], depth + 1) end
        end
    end
end

-- Current value of a game topic, subscribing this instance to changes.
function View:read(inst, topic, arg)
    local data = self.data
    if not data then return nil end
    local key = topic .. "\0" .. Util.key(arg)
    local sub = inst.subs[key]
    if not sub then
        local view = self
        sub = { token = data:subscribe(topic, arg, function() view:invalidate() end) }
        inst.subs[key] = sub
    end
    sub.pass = self.pass
    return data:get(topic, arg)
end

function View:measureText(text, size, maxWidth)
    return self.toolkit:measureText(text, size, maxWidth)
end

-- Place one widget of this instance. Creates it on first use, then only sends what changed.
function View:widget(inst, role, kind, x, y, w, h, props, handlers)
    if not WIDGET_KINDS[kind] then error("unknown widget kind " .. tostring(kind)) end
    local toolkit = self.toolkit
    local record = inst.widgets[role]
    if record and record.kind ~= kind then
        toolkit:release(record.handle)
        self.widgetCount = self.widgetCount - 1
        record = nil
    end
    if not record then
        record = { kind = kind, handlers = {} }
        record.handle = toolkit:create(self.root, kind, inst.path .. "#" .. role)
        inst.widgets[role] = record
        self.widgetCount = self.widgetCount + 1
    end
    record.pass = self.pass
    if handlers then
        for event, fn in pairs(handlers) do
            if record.handlers[event] == nil then
                local slot = record.handlers
                toolkit:on(record.handle, event, function(...)
                    local current = slot[event]
                    if current then return current(...) end
                end)
            end
            record.handlers[event] = fn
        end
    end
    if not sameProps(record.props, props) then
        record.props = props
        toolkit:setProps(record.handle, props)
    end
    if record.x ~= x or record.y ~= y or record.w ~= w or record.h ~= h then
        record.x, record.y, record.w, record.h = x, y, w, h
        toolkit:setRect(record.handle, x, y, w, h)
    end
    return record.handle
end

local function releaseInstance(self, inst)
    for role, record in pairs(inst.widgets) do
        self.toolkit:release(record.handle)
        self.widgetCount = self.widgetCount - 1
        inst.widgets[role] = nil
    end
    if self.data then
        for key, sub in pairs(inst.subs) do
            self.data:unsubscribe(sub.token)
            inst.subs[key] = nil
        end
    end
end

-- Bind a node to its instance for this pass (creating or replacing it as needed).
function View:instance(node)
    local path = node.path
    local inst = self.instances[path]
    if inst and inst.type ~= node.type then
        releaseInstance(self, inst)
        inst = nil
    end
    if not inst then
        inst = { path = path, type = node.type, widgets = {}, subs = {} }
        self.instances[path] = inst
    end
    if inst.pass == self.pass then return nil end -- same path twice in one tree: draw once
    inst.pass = self.pass
    inst.node = node
    inst.props = node.props or {}
    inst.stateKey = node.statementId or path
    return inst
end

function View:component(inst)
    return FC.Components[inst.type] or FC.Components.Unsupported
end

-- Height a node wants at this width. Returns the instance too (nil when the node is skipped).
function View:measure(node, width)
    local inst = self:instance(node)
    if not inst then return 0, nil end
    inst.width = width
    inst.height = self:component(inst).measure(self, inst, width) or 0
    return inst.height, inst
end

function View:paint(inst, x, y)
    self:component(inst).paint(self, inst, x, y, inst.width, inst.height)
end

-- Vertical stack helpers used by Panel, Column and nested panels.
function View:measureStack(children, width, gap)
    local total, list, count = 0, {}, 0
    if type(children) == "table" then
        for i = 1, #children do
            local child = children[i]
            if Util.isNode(child) then
                local height, inst = self:measure(child, width)
                if inst then
                    count = count + 1
                    list[count] = inst
                    total = total + height
                end
            end
        end
    end
    if count > 1 then total = total + gap * (count - 1) end
    return total, list
end

function View:paintStack(list, x, y, gap)
    for i = 1, #list do
        local inst = list[i]
        self:paint(inst, x, y)
        y = y + inst.height + gap
    end
end

local function sweep(self)
    local pass = self.pass
    for path, inst in pairs(self.instances) do
        if inst.pass ~= pass then
            releaseInstance(self, inst)
            self.instances[path] = nil
        else
            for role, record in pairs(inst.widgets) do
                if record.pass ~= pass then
                    self.toolkit:release(record.handle)
                    self.widgetCount = self.widgetCount - 1
                    inst.widgets[role] = nil
                end
            end
            if self.data then
                for key, sub in pairs(inst.subs) do
                    if sub.pass ~= pass then
                        self.data:unsubscribe(sub.token)
                        inst.subs[key] = nil
                    end
                end
            end
        end
    end
end

-- Drop saved state of components that no longer exist. Only once the program is complete,
-- so a half-streamed program never throws away ticks.
local function pruneState(self)
    local components = self.store.components
    if type(components) ~= "table" then return end
    local alive = {}
    for _, inst in pairs(self.instances) do alive[inst.stateKey] = true end
    for key in pairs(self.kept) do alive[key] = true end
    for key in pairs(components) do
        if not alive[key] then components[key] = nil end
    end
end

local function render(self)
    local node = self.rootNode
    if not node then return end
    local toolkit = self.toolkit
    if not self.root then self.root = toolkit:createRoot(self.panelId) end
    self.pass = self.pass + 1
    self.kept = {}

    local title, width, children, gap
    if node.type == "Panel" then
        local props = node.props or {}
        title = type(props.title) == "string" and props.title or self.title
        width = type(props.width) == "number" and props.width or Theme.panelWidth
        children = props.children
        gap = Theme.panelGap
        local inst = self:instance(node) -- the root panel has an instance but no widgets
        if inst then inst.width, inst.height = width, 0 end
    else
        -- A program whose entry is not a Panel still gets a window.
        title, width, children, gap = self.title, Theme.panelWidth, { node }, Theme.panelGap
    end
    width = Util.clamp(math.floor(width + 0.5), Theme.panelMinWidth, Theme.panelMaxWidth)

    local pad = Theme.panelPadding
    local inner = width - pad * 2
    local contentHeight, list = self:measureStack(children, inner, gap)
    self:paintStack(list, pad, pad, gap)
    sweep(self)

    local height = math.floor(contentHeight + pad * 2 + 0.5)
    if title ~= self.rootTitle then
        self.rootTitle = title
        toolkit:setRootProps(self.root, { title = title })
    end
    if width ~= self.rootWidth or height ~= self.rootHeight then
        self.rootWidth, self.rootHeight = width, height
        toolkit:setRootSize(self.root, width, height)
    end
    if self.finished then pruneState(self) end
end

-- Paint now. Errors are contained: the last good widgets stay on screen.
function View:flush()
    if self.destroyed then return false end
    local ok, err = pcall(render, self)
    if not ok and self.onError then self.onError(tostring(err)) end
    return ok
end

function View:destroy()
    if self.destroyed then return end
    self.destroyed = true
    for path, inst in pairs(self.instances) do
        releaseInstance(self, inst)
        self.instances[path] = nil
    end
    if self.root then
        self.toolkit:destroyRoot(self.root)
        self.root = nil
    end
end
