-- Preview toolkit: docs/contracts.md section 5.1 for the browser.
--
-- The renderer core decides which widgets exist and where they go. This file only forwards
-- those decisions to the page as small command records, host.send(op, id, ...), and brings
-- events back (toggle, click, the next-frame tick). No table or function ever crosses the
-- boundary: colours and props are flattened here, handlers stay in Lua keyed by widget id.
--
-- Commands (op, id, arguments):
--   root.create   rootId, panelId
--   root.props    rootId, title
--   root.size     rootId, width, height          content size in UI units
--   root.destroy  rootId
--   create        id, rootId, kind, key          kind: text | bar | check | icon | rect
--   props.text    id, text, size, align, wrap, r, g, b, a      r == nil: theme default colour
--   props.bar     id, value, max, text, r, g, b, a
--   props.check   id, label, checked
--   props.icon    id, texture, itemId, size, countdown   countdown: the time left on the
--                                                        icon ("2m", "45"), or nil
--   props.rect    id, r, g, b, a
--   rect          id, x, y, width, height        content coordinates, origin top left
--   on            id, event                      the page should report this event for the widget
--   release       id
--   schedule      0                              call toolkit:tick() on the next frame
--   measure       0, text, size, maxWidth  ->  width, height   (the only command with a result)
--   warn          0, message
local _, ns = ...
local Studio = ns.Studio

local Toolkit = {}
Toolkit.__index = Toolkit
Studio.PreviewToolkit = Toolkit

local KINDS = { text = true, bar = true, check = true, icon = true, rect = true, timer = true,
    unitbar = true, slider = true }
local EVENTS = { toggle = true, click = true, change = true }
local ALIGN = { left = "left", center = "center", right = "right" }
local DEFAULT_TEXT_SIZE = 12

local function isNumber(value)
    return type(value) == "number" and value == value
end

-- Colours arrive as { r = , g = , b = , a = } (or positional). nil means theme default.
local function color(value)
    if type(value) ~= "table" then return nil, nil, nil, nil end
    local r, g, b, a = value.r or value[1], value.g or value[2], value.b or value[3], value.a or value[4]
    if not (isNumber(r) and isNumber(g) and isNumber(b)) then return nil, nil, nil, nil end
    if not isNumber(a) then a = 1 end
    return r, g, b, a
end

local function text(value)
    if type(value) == "string" then return value end
    return ""
end

-- host: { send = function(op, id, ...) end }
-- opts.readTimer(key) -> { status, remaining, total, fill } for timer widgets (the mock
-- character's MockData:timer); without it every timer reads unknown.
-- opts.readUnit(key) -> { status = "known", value, max } for unit bars (MockData:unit).
function Toolkit.new(host, opts)
    if type(host) ~= "table" or type(host.send) ~= "function" then
        error("PreviewToolkit.new needs a host with a send function", 2)
    end
    local self = setmetatable({}, Toolkit)
    self.host = host
    self.readTimer = type(opts) == "table" and opts.readTimer or nil
    self.readUnit = type(opts) == "table" and opts.readUnit or nil
    self.nextId = 0
    self.roots = {}     -- id -> root handle
    self.widgets = {}   -- id -> widget handle
    self.queue = {}     -- scheduled callbacks for the next tick
    self.queued = 0
    self.tickRequested = false
    self.widgetCount = 0
    return self
end

local function newId(self)
    self.nextId = self.nextId + 1
    return self.nextId
end

local function warn(self, message)
    self.host.send("warn", 0, message)
end

-- A handle is usable when this toolkit made it and it was not released.
local function live(self, widget, what)
    if type(widget) ~= "table" or self.widgets[widget.id] ~= widget then
        warn(self, what .. " on a widget that is not live")
        return false
    end
    return true
end

---------------------------------------------------------------------------------------------
-- Roots

function Toolkit:createRoot(panelId)
    local root = { id = newId(self), panelId = panelId, isRoot = true }
    self.roots[root.id] = root
    self.host.send("root.create", root.id, text(panelId))
    return root
end

local function liveRoot(self, root, what)
    if type(root) ~= "table" or self.roots[root.id] ~= root then
        warn(self, what .. " on a root that is not live")
        return false
    end
    return true
end

function Toolkit:setRootProps(root, props)
    if not liveRoot(self, root, "setRootProps") then return end
    props = props or {}
    root.title = text(props.title)
    self.host.send("root.props", root.id, root.title)
end

function Toolkit:setRootSize(root, width, height)
    if not liveRoot(self, root, "setRootSize") then return end
    if not (isNumber(width) and isNumber(height)) then
        warn(self, "setRootSize needs numbers")
        return
    end
    root.width, root.height = width, height
    self.host.send("root.size", root.id, width, height)
end

function Toolkit:destroyRoot(root)
    if not liveRoot(self, root, "destroyRoot") then return end
    -- Widgets still alive under this root go with it.
    local ids, count = {}, 0
    for id, widget in pairs(self.widgets) do
        if widget.root == root then
            count = count + 1
            ids[count] = id
        end
    end
    table.sort(ids)
    for i = 1, count do self:release(self.widgets[ids[i]]) end
    self.roots[root.id] = nil
    self.host.send("root.destroy", root.id)
end

---------------------------------------------------------------------------------------------
-- Widgets

function Toolkit:create(root, kind, key)
    if not KINDS[kind] then error("preview toolkit: unknown widget kind " .. tostring(kind), 2) end
    if type(root) ~= "table" or self.roots[root.id] ~= root then
        error("preview toolkit: create needs a live root", 2)
    end
    local widget = { id = newId(self), kind = kind, key = key, root = root, handlers = {} }
    self.widgets[widget.id] = widget
    self.widgetCount = self.widgetCount + 1
    -- A timer is drawn as a bar: the browser has no game timers, only the mock's numbers.
    local drawn = (kind == "timer" or kind == "unitbar") and "bar" or kind
    self.host.send("create", widget.id, root.id, drawn, text(key))
    return widget
end

local SETTERS = {}

function SETTERS.text(self, widget, props)
    local size = isNumber(props.size) and props.size or DEFAULT_TEXT_SIZE
    local r, g, b, a = color(props.color)
    self.host.send("props.text", widget.id, text(props.text), size,
        ALIGN[props.align] or "left", props.wrap == true, r, g, b, a)
end

function SETTERS.slider(self, widget, props)
    local low = isNumber(props.min) and props.min or 0
    local high = isNumber(props.max) and props.max or low + 1
    local step = isNumber(props.step) and props.step or 0
    local value = isNumber(props.value) and props.value or low
    self.host.send("props.slider", widget.id, value, low, high, step)
end

function SETTERS.bar(self, widget, props)
    local value = isNumber(props.value) and props.value or 0
    local max = isNumber(props.max) and props.max or 0
    local r, g, b, a = color(props.color)
    local label = type(props.text) == "string" and props.text or nil
    self.host.send("props.bar", widget.id, value, max, label, r, g, b, a)
end

-- The timer state has the shape of the game's Addon.Timers.read, with plain numbers only.
local function timerText(seconds)
    local fns = ns.FrameCraft.Functions
    return fns.Duration({ seconds = math.ceil(seconds) })
end

function SETTERS.timer(self, widget, props)
    local state
    local read = self.readTimer
    if type(read) == "function" and type(props.timer) == "string" then
        local ok, result = pcall(read, props.timer)
        if ok and type(result) == "table" then state = result end
    end
    local r, g, b, a = color(props.color)
    local status = state and state.status
    local value, max, label = 0, 1, "--"
    if status == "ready" then
        value, label = 1, "Ready"
    elseif status == "steady" then
        value, label = 1, ""
    elseif status == "running" and isNumber(state.remaining) and isNumber(state.total)
        and state.total > 0 then
        max = state.total
        value = state.fill and state.total - state.remaining or state.remaining
        label = timerText(state.remaining)
    end
    self.host.send("props.bar", widget.id, value, max, label, r, g, b, a)
end

function SETTERS.unitbar(self, widget, props)
    local state
    local read = self.readUnit
    if type(read) == "function" and type(props.unit) == "string" then
        local ok, result = pcall(read, props.unit)
        if ok and type(result) == "table" then state = result end
    end
    local r, g, b, a = color(props.color)
    if state and state.status == "known" and isNumber(state.value) and isNumber(state.max) then
        local top = math.max(state.max, 1)
        local int = ns.FrameCraft.Util.int
        self.host.send("props.bar", widget.id, math.min(math.max(state.value, 0), top), top,
            int(state.value) .. " / " .. int(top), r, g, b, a)
    else
        self.host.send("props.bar", widget.id, 0, 1, "--", r, g, b, a)
    end
end

function SETTERS.check(self, widget, props)
    self.host.send("props.check", widget.id, text(props.label), props.checked == true)
end

function SETTERS.icon(self, widget, props)
    local texture = type(props.texture) == "string" and props.texture or nil
    if type(props.portrait) == "string" then texture = "portrait of " .. props.portrait end
    local itemId = isNumber(props.itemId) and props.itemId or nil
    local size = isNumber(props.size) and props.size or nil
    -- An icon with a timer key: the time left, written as the game writes it on a cooldown.
    local countdown
    local read = self.readTimer
    if type(read) == "function" and type(props.timer) == "string" and props.timer ~= "" then
        local ok, state = pcall(read, props.timer)
        if ok and type(state) == "table" and state.status == "running" and isNumber(state.remaining) then
            local left = math.max(math.ceil(state.remaining), 0)
            if left >= 3600 then
                countdown = string.format("%dh", math.ceil(left / 3600))
            elseif left >= 60 then
                countdown = string.format("%dm", math.ceil(left / 60))
            else
                countdown = string.format("%d", left)
            end
        end
    end
    self.host.send("props.icon", widget.id, texture, itemId, size, countdown)
end

function SETTERS.rect(self, widget, props)
    local r, g, b, a = color(props.color)
    self.host.send("props.rect", widget.id, r, g, b, a)
end

function Toolkit:setProps(widget, props)
    if not live(self, widget, "setProps") then return end
    SETTERS[widget.kind](self, widget, props or {})
end

function Toolkit:setRect(widget, x, y, w, h)
    if not live(self, widget, "setRect") then return end
    if not (isNumber(x) and isNumber(y) and isNumber(w) and isNumber(h)) then
        warn(self, "setRect needs numbers")
        return
    end
    self.host.send("rect", widget.id, x, y, w, h)
end

function Toolkit:on(widget, event, fn)
    if not live(self, widget, "on") then return end
    if not EVENTS[event] then error("preview toolkit: unknown event " .. tostring(event), 2) end
    local first = widget.handlers[event] == nil
    widget.handlers[event] = fn
    if first and fn ~= nil then self.host.send("on", widget.id, event) end
end

function Toolkit:release(widget)
    if not live(self, widget, "release") then return end
    self.widgets[widget.id] = nil
    self.widgetCount = self.widgetCount - 1
    widget.handlers = {}
    widget.released = true
    self.host.send("release", widget.id)
end

---------------------------------------------------------------------------------------------
-- Text measurement and the frame tick

function Toolkit:measureText(value, size, maxWidth)
    if not isNumber(size) then size = DEFAULT_TEXT_SIZE end
    if not isNumber(maxWidth) then maxWidth = nil end
    local width, height = self.host.send("measure", 0, text(value), size, maxWidth)
    if not isNumber(width) or not isNumber(height) then
        -- A host that cannot measure (no page yet): a rough, deterministic estimate.
        width = #text(value) * size * 0.5
        height = size * 1.25
        if maxWidth and maxWidth > 0 and width > maxWidth then
            height = height * math.floor((width + maxWidth - 1) / maxWidth)
            width = maxWidth
        end
    end
    return width, height
end

function Toolkit:schedule(fn)
    if type(fn) ~= "function" then error("preview toolkit: schedule needs a function", 2) end
    self.queued = self.queued + 1
    self.queue[self.queued] = fn
    if not self.tickRequested then
        self.tickRequested = true
        self.host.send("schedule", 0)
    end
end

-- Callbacks waiting for the next tick.
function Toolkit:pending()
    return self.queued
end

-- The page calls this once per frame after a "schedule" command. Runs what was queued before
-- the call; callbacks scheduled while running wait for the next tick. Returns how many ran.
-- Every callback runs even when an earlier one fails; the first error is raised afterwards.
function Toolkit:tick()
    local queue, count = self.queue, self.queued
    self.queue, self.queued, self.tickRequested = {}, 0, false
    local firstError
    for i = 1, count do
        local ok, err = pcall(queue[i])
        if not ok and firstError == nil then firstError = err end
    end
    if firstError ~= nil then error(firstError, 0) end
    return count
end

-- The page reports an event for a widget id. Unknown or released ids are ignored (a click can
-- race with a release). Returns true when a handler ran.
function Toolkit:dispatch(id, event, arg)
    local widget = self.widgets[id]
    if not widget then return false end
    local handler = widget.handlers[event]
    if not handler then return false end
    if event == "toggle" then
        handler(arg == true)
    elseif event == "change" then
        if not isNumber(arg) then return false end
        handler(arg)
    else
        handler()
    end
    return true
end
