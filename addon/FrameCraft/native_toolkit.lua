-- Native toolkit: the WoW implementation of docs/contracts.md section 5.1.
--
-- The renderer core asks for flat widgets under a root window and positions them in content
-- coordinates (origin top left, y down). This file turns that into CreateFrame calls.
--
--   * Frames are never destroyed (WoW cannot free them): roots and widgets are pooled.
--     release() hides the frame, clears its anchors and scripts and resets its state.
--   * No frame is named, so nothing lands in the global table.
--   * No templates, secure frames or protected calls: only Frame, StatusBar, CheckButton,
--     Texture and FontString, the set the FatCooldowns addon already uses on Interface 16001.
--   * Text from a panel definition is data: "|" is escaped so it cannot start a UI escape code.
local _, ns = ...
local Addon = ns.FrameCraft.Addon

local Toolkit = {}
Toolkit.__index = Toolkit
Addon.NativeToolkit = Toolkit

local floor, ceil, max, min = math.floor, math.ceil, math.max, math.min
local plainNumber = Addon.plainNumber
local displayText = Addon.displayText

local KINDS = { text = true, bar = true, check = true, icon = true, rect = true }

local THEME = {
    titleHeight = 22,
    textSize = 12,
    titleSize = 12,
    barTextSize = 11,
    checkBox = 16,
    checkGap = 6,
    background = { 0.05, 0.05, 0.07, 1 },        -- opaque: world text must not show through
    titleBar = { 0.13, 0.14, 0.19, 1 },
    borderUnlocked = { 1.00, 0.82, 0.00, 0.80 },
    borderLocked = { 0.00, 0.00, 0.00, 0.90 },
    title = { 1.00, 0.82, 0.00, 1 },
    text = { 1, 1, 1, 1 },
    bar = { 0.25, 0.55, 0.95, 1 },
    barBackground = { 0, 0, 0, 0.55 },
    rect = { 1, 1, 1, 0.12 },
    barTexture = "Interface\\TargetingFrame\\UI-StatusBar",
    checkBoxTexture = "Interface\\Buttons\\UI-CheckBox-Up",
    checkMarkTexture = "Interface\\Buttons\\UI-CheckBox-Check",
    checkHighlightTexture = "Interface\\Buttons\\UI-CheckBox-Highlight",
    fallbackFont = "Fonts\\FRIZQT__.TTF",
}
Toolkit.THEME = THEME

-- Icon names a panel may ask for. Anything else draws the question mark.
local ICONS = {
    question = "Interface\\Icons\\INV_Misc_QuestionMark",
    gold = "Interface\\MoneyFrame\\UI-GoldIcon",
    silver = "Interface\\MoneyFrame\\UI-SilverIcon",
    copper = "Interface\\MoneyFrame\\UI-CopperIcon",
    bag = "Interface\\Icons\\INV_Misc_Bag_08",
    check = "Interface\\Buttons\\UI-CheckBox-Check",
}
Toolkit.ICONS = ICONS

local FRAME_SCRIPTS = { "OnMouseUp", "OnEnter", "OnLeave", "OnUpdate" }

-- helpers ---------------------------------------------------------------------------------

local function color(value, default)
    if type(value) ~= "table" then value = default end
    local r = plainNumber(value[1] or value.r) or default[1]
    local g = plainNumber(value[2] or value.g) or default[2]
    local b = plainNumber(value[3] or value.b) or default[3]
    local a = plainNumber(value[4] or value.a) or default[4] or 1
    return r, g, b, a
end

-- SetFont reports a missing font file by returning false (FatCooldowns TRICKS.md section 7),
-- and a FontString without any font cannot take text at all, so fall back twice.
local function applyFont(fontString, size)
    size = plainNumber(size) or THEME.textSize
    if size < 6 then size = 6 elseif size > 64 then size = 64 end
    local font = STANDARD_TEXT_FONT or THEME.fallbackFont
    local ok = fontString:SetFont(font, size, "")
    if ok == false or not fontString:GetFont() then
        fontString:SetFont(THEME.fallbackFont, size, "")
        if not fontString:GetFont() and GameFontNormal then
            fontString:SetFontObject(GameFontNormal)
        end
    end
    return size
end

local function safeCall(self, where, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then
        local handler = self.onError
        if handler then pcall(handler, where, err) end
    end
    return ok
end

-- construction ----------------------------------------------------------------------------

-- opts.prefs(panelId) -> the persisted settings table of that panel ({ point, x, y, locked,
--                        hidden }); optional, a private table is used without it.
-- opts.onError(where, err) -> called for errors caught in scheduled callbacks and handlers.
function Toolkit.new(opts)
    opts = opts or {}
    local self = setmetatable({}, Toolkit)
    self.prefsFor = opts.prefs
    self.onError = opts.onError
    self.localPrefs = {}
    self.roots = {}                -- panelId -> live root
    self.rootPool = {}
    self.pools = { text = {}, bar = {}, check = {}, icon = {}, rect = {} }
    self.built = { root = 0, text = 0, bar = 0, check = 0, icon = 0, rect = 0 }
    self.liveWidgets = 0
    self.queue = {}
    self.queued = {}
    self.flushPending = false
    self.measureCache = {}
    self.measureCount = 0
    self.limbo = CreateFrame("Frame", nil, UIParent)   -- hidden parent of pooled widgets
    self.limbo:Hide()
    self.flush = function() self:_flush() end
    return self
end

function Toolkit:_prefs(panelId)
    local prefs
    if self.prefsFor then
        local ok, value = pcall(self.prefsFor, panelId)
        if ok and type(value) == "table" then prefs = value end
    end
    if not prefs then
        prefs = self.localPrefs[panelId]
        if not prefs then
            prefs = { locked = false, hidden = false }
            self.localPrefs[panelId] = prefs
        end
    end
    return prefs
end

-- roots -----------------------------------------------------------------------------------

local function edge(frame, r, g, b, a)
    local texture = frame:CreateTexture(nil, "BORDER")
    texture:SetColorTexture(r, g, b, a)
    return texture
end

local function buildRootFrame(self)
    self.built.root = self.built.root + 1
    local frame = CreateFrame("Frame", nil, UIParent)
    frame:SetFrameStrata("HIGH")            -- above most addon frames
    frame:SetMovable(true)
    frame:SetClampedToScreen(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetSize(200, THEME.titleHeight + 20)

    local background = frame:CreateTexture(nil, "BACKGROUND")
    background:SetAllPoints(frame)
    background:SetColorTexture(color(nil, THEME.background))

    local titleBar = frame:CreateTexture(nil, "BORDER")
    titleBar:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    titleBar:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
    titleBar:SetHeight(THEME.titleHeight)
    titleBar:SetColorTexture(color(nil, THEME.titleBar))

    local r, g, b, a = color(nil, THEME.borderUnlocked)
    local edges = { edge(frame, r, g, b, a), edge(frame, r, g, b, a),
        edge(frame, r, g, b, a), edge(frame, r, g, b, a) }
    edges[1]:SetPoint("BOTTOMLEFT", frame, "TOPLEFT", -1, 0)        -- top
    edges[1]:SetPoint("BOTTOMRIGHT", frame, "TOPRIGHT", 1, 0)
    edges[1]:SetHeight(1)
    edges[2]:SetPoint("TOPLEFT", frame, "BOTTOMLEFT", -1, 0)        -- bottom
    edges[2]:SetPoint("TOPRIGHT", frame, "BOTTOMRIGHT", 1, 0)
    edges[2]:SetHeight(1)
    edges[3]:SetPoint("TOPRIGHT", frame, "TOPLEFT", 0, 0)           -- left
    edges[3]:SetPoint("BOTTOMRIGHT", frame, "BOTTOMLEFT", 0, 0)
    edges[3]:SetWidth(1)
    edges[4]:SetPoint("TOPLEFT", frame, "TOPRIGHT", 0, 0)           -- right
    edges[4]:SetPoint("BOTTOMLEFT", frame, "BOTTOMRIGHT", 0, 0)
    edges[4]:SetWidth(1)

    local title = frame:CreateFontString(nil, "OVERLAY")
    applyFont(title, THEME.titleSize)
    title:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, 0)
    title:SetPoint("BOTTOMRIGHT", frame, "TOPRIGHT", -8, -THEME.titleHeight)
    title:SetJustifyH("LEFT")
    title:SetJustifyV("MIDDLE")
    title:SetWordWrap(false)
    title:SetTextColor(color(nil, THEME.title))

    local content = CreateFrame("Frame", nil, frame)
    content:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -THEME.titleHeight)
    content:SetSize(200, 20)

    return { frame = frame, content = content, title = title, edges = edges }
end

function Toolkit:_place(root)
    local prefs, frame = root.prefs, root.frame
    frame:ClearAllPoints()
    local x, y = plainNumber(prefs.x), plainNumber(prefs.y)
    if x and y then
        -- Anchored by its top edge so the window grows downward when its content changes.
        local point = prefs.point == "TOP" and "TOP" or "TOPLEFT"
        frame:SetPoint(point, UIParent, "BOTTOMLEFT", x, y)
    else
        local step = root.slot % 8             -- cascade windows that were never moved
        frame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 40 + 28 * step, -140 - 28 * step)
    end
end

function Toolkit:_applyLock(root)
    local locked = root.prefs.locked == true
    root.frame:EnableMouse(not locked)
    local r, g, b, a = color(nil, locked and THEME.borderLocked or THEME.borderUnlocked)
    for i = 1, #root.edges do
        root.edges[i]:SetColorTexture(r, g, b, a)
    end
end

function Toolkit:_applyShown(root)
    if root.prefs.hidden == true then root.frame:Hide() else root.frame:Show() end
end

function Toolkit:_savePosition(root)
    local left, top = plainNumber(root.frame:GetLeft()), plainNumber(root.frame:GetTop())
    if left and top then
        root.prefs.point, root.prefs.x, root.prefs.y = "TOPLEFT", left, top
    end
    self:_place(root)
end

function Toolkit:createRoot(panelId)
    if type(panelId) ~= "string" or panelId == "" then
        error("createRoot: panelId must be a non-empty string", 2)
    end
    local existing = self.roots[panelId]
    if existing then self:destroyRoot(existing) end

    local parts = table.remove(self.rootPool) or buildRootFrame(self)
    local slot = 0
    for _ in pairs(self.roots) do slot = slot + 1 end
    local root = {
        toolkit = self, panelId = panelId, slot = slot,
        frame = parts.frame, content = parts.content, titleText = parts.title,
        edges = parts.edges, parts = parts,
        widgets = {}, prefs = self:_prefs(panelId), alive = true,
        width = 200, height = 20,
    }
    self.roots[panelId] = root

    local frame = root.frame
    frame:SetScript("OnDragStart", function(f)
        if root.alive and root.prefs.locked ~= true then
            root.moving = true
            f:StartMoving()
        end
    end)
    frame:SetScript("OnDragStop", function(f)
        if not root.moving then return end
        root.moving = false
        f:StopMovingOrSizing()
        if root.alive then self:_savePosition(root) end
    end)
    root.titleText:SetText("")
    frame:SetSize(root.width, root.height + THEME.titleHeight)
    root.content:SetSize(root.width, root.height)
    self:_place(root)
    self:_applyLock(root)
    self:_applyShown(root)
    return root
end

function Toolkit:setRootProps(root, props)
    if not (root and root.alive) or type(props) ~= "table" then return end
    if props.title ~= nil then
        root.title = displayText(props.title, 320)
        root.titleText:SetText(root.title)
    end
end

function Toolkit:setRootSize(root, width, height)
    if not (root and root.alive) then return end
    width = max(plainNumber(width) or root.width, 1)
    height = max(plainNumber(height) or root.height, 1)
    root.width, root.height = width, height
    root.content:SetSize(width, height)
    root.frame:SetSize(width, height + THEME.titleHeight)
end

function Toolkit:destroyRoot(root)
    if not (root and root.alive) then return end
    local owned = {}
    for widget in pairs(root.widgets) do owned[#owned + 1] = widget end
    for i = 1, #owned do self:release(owned[i]) end
    root.alive = false
    if root.moving then
        root.moving = false
        root.frame:StopMovingOrSizing()
    end
    local frame = root.frame
    frame:SetScript("OnDragStart", nil)
    frame:SetScript("OnDragStop", nil)
    frame:Hide()
    frame:ClearAllPoints()
    root.titleText:SetText("")
    if self.roots[root.panelId] == root then self.roots[root.panelId] = nil end
    self.rootPool[#self.rootPool + 1] = root.parts
end

-- widgets ---------------------------------------------------------------------------------

local builders = {}

function builders.text(self)
    local frame = CreateFrame("Frame", nil, self.limbo)
    local fontString = frame:CreateFontString(nil, "ARTWORK")
    applyFont(fontString, THEME.textSize)      -- a FontString without a font rejects SetText
    fontString:SetAllPoints(frame)
    fontString:SetJustifyV("TOP")
    return { frame = frame, fontString = fontString }
end

function builders.bar(self)
    local frame = CreateFrame("StatusBar", nil, self.limbo)
    frame:SetStatusBarTexture(THEME.barTexture)
    frame:SetMinMaxValues(0, 1)
    frame:SetValue(0)
    local background = frame:CreateTexture(nil, "BACKGROUND")
    background:SetAllPoints(frame)
    background:SetColorTexture(color(nil, THEME.barBackground))
    local fontString = frame:CreateFontString(nil, "OVERLAY")
    applyFont(fontString, THEME.barTextSize)
    fontString:SetPoint("LEFT", frame, "LEFT", 4, 0)
    fontString:SetPoint("RIGHT", frame, "RIGHT", -4, 0)
    fontString:SetJustifyH("CENTER")
    fontString:SetWordWrap(false)
    return { frame = frame, fontString = fontString }
end

function builders.check(self)
    local frame = CreateFrame("Frame", nil, self.limbo)
    local box = THEME.checkBox
    local button = CreateFrame("CheckButton", nil, frame)
    button:SetSize(box, box)
    button:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    local boxTexture = button:CreateTexture(nil, "ARTWORK")
    boxTexture:SetAllPoints(button)
    boxTexture:SetTexture(THEME.checkBoxTexture)
    local mark = button:CreateTexture(nil, "OVERLAY")
    mark:SetAllPoints(button)
    mark:SetTexture(THEME.checkMarkTexture)
    mark:Hide()
    local highlight = button:CreateTexture(nil, "HIGHLIGHT")
    highlight:SetAllPoints(button)
    highlight:SetTexture(THEME.checkHighlightTexture)
    highlight:SetBlendMode("ADD")
    local fontString = frame:CreateFontString(nil, "ARTWORK")
    applyFont(fontString, THEME.textSize)
    fontString:SetPoint("TOPLEFT", frame, "TOPLEFT", box + THEME.checkGap, 0)
    fontString:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
    fontString:SetJustifyH("LEFT")
    fontString:SetJustifyV("MIDDLE")
    fontString:SetWordWrap(true)
    return { frame = frame, button = button, mark = mark, fontString = fontString }
end

function builders.icon(self)
    local frame = CreateFrame("Frame", nil, self.limbo)
    local texture = frame:CreateTexture(nil, "ARTWORK")
    texture:SetAllPoints(frame)
    return { frame = frame, texture = texture }
end

function builders.rect(self)
    local frame = CreateFrame("Frame", nil, self.limbo)
    local texture = frame:CreateTexture(nil, "BACKGROUND")
    texture:SetAllPoints(frame)
    texture:SetColorTexture(color(nil, THEME.rect))
    return { frame = frame, texture = texture }
end

local function live(widget)
    return type(widget) == "table" and widget.released == false and widget.root ~= nil
end

-- The tick box always follows the click, with or without listeners; the script is put back
-- every time the widget leaves the pool because release() clears it. The state is kept on the
-- widget and pushed to the button, so it does not matter whether the client flips the
-- CheckButton before or after it runs OnClick.
local function armCheck(toolkit, widget)
    widget.checked = false
    widget.button:SetScript("OnClick", function(button)
        if not live(widget) then return end
        local checked = not widget.checked
        widget.checked = checked
        button:SetChecked(checked)
        widget.mark:SetShown(checked)
        local handlers = widget.handlers
        if handlers.toggle then safeCall(toolkit, "toggle handler", handlers.toggle, checked) end
        if handlers.click then safeCall(toolkit, "click handler", handlers.click) end
    end)
end

function Toolkit:create(root, kind, key)
    if not (root and root.alive and root.toolkit == self) then
        error("create: root is not a live root of this toolkit", 2)
    end
    if not KINDS[kind] then
        error("create: unknown widget kind '" .. tostring(kind) .. "'", 2)
    end
    local widget = table.remove(self.pools[kind])
    if not widget then
        widget = builders[kind](self)
        widget.kind = kind
        self.built[kind] = self.built[kind] + 1
    end
    widget.root = root
    widget.key = key
    widget.released = false
    widget.handlers = {}
    widget.fontSize = nil
    root.widgets[widget] = true
    self.liveWidgets = self.liveWidgets + 1
    widget.frame:SetParent(root.content)
    widget.frame:Show()
    if kind == "check" then armCheck(self, widget) end
    return widget
end

local setters = {}

function setters.text(widget, props)
    local fontString = widget.fontString
    local size = plainNumber(props.size) or THEME.textSize
    if widget.fontSize ~= size then
        applyFont(fontString, size)
        widget.fontSize = size
    end
    fontString:SetTextColor(color(props.color, THEME.text))
    local align = props.align
    fontString:SetJustifyH(align == "center" and "CENTER" or align == "right" and "RIGHT" or "LEFT")
    fontString:SetWordWrap(props.wrap == true)
    fontString:SetText(displayText(props.text))
end

function setters.bar(widget, props)
    local frame, fontString = widget.frame, widget.fontString
    local maximum = plainNumber(props.max)
    if not maximum or maximum <= 0 then maximum = 1 end
    local value = plainNumber(props.value) or 0
    if value < 0 then value = 0 elseif value > maximum then value = maximum end
    frame:SetMinMaxValues(0, maximum)
    frame:SetValue(value)
    frame:SetStatusBarColor(color(props.color, THEME.bar))
    if widget.fontSize ~= THEME.barTextSize then
        applyFont(fontString, THEME.barTextSize)
        widget.fontSize = THEME.barTextSize
    end
    fontString:SetText(displayText(props.text))
end

function setters.check(widget, props)
    local fontString = widget.fontString
    if widget.fontSize ~= THEME.textSize then
        applyFont(fontString, THEME.textSize)
        widget.fontSize = THEME.textSize
    end
    local checked = props.checked == true
    widget.checked = checked
    widget.button:SetChecked(checked)
    widget.mark:SetShown(checked)
    fontString:SetTextColor(color(nil, THEME.text))
    fontString:SetText(displayText(props.label))
end

local function itemIcon(itemId)
    local id = plainNumber(itemId)
    if not id then return nil end
    local icon
    local api = C_Item
    if api and api.GetItemIconByID then
        local ok, value = pcall(api.GetItemIconByID, id)
        if ok then icon = Addon.plain(value) end
    end
    if icon == nil and GetItemIcon then
        local ok, value = pcall(GetItemIcon, id)
        if ok then icon = Addon.plain(value) end
    end
    return icon
end

function setters.icon(widget, props)
    local texture = widget.texture
    local chosen, cropped = nil, false
    local requested = Addon.plain(props.texture)
    if type(requested) == "string" then
        chosen = ICONS[requested]
    elseif type(requested) == "number" then
        chosen, cropped = requested, true          -- a file id handed over by the data source
    end
    if chosen == nil and props.itemId ~= nil then
        chosen = itemIcon(props.itemId)
        cropped = chosen ~= nil
    end
    if chosen == nil then chosen, cropped = ICONS.question, true end
    texture:SetTexture(chosen)
    if cropped then
        texture:SetTexCoord(0.07, 0.93, 0.07, 0.93)   -- trim the built-in icon border
    else
        texture:SetTexCoord(0, 1, 0, 1)
    end
end

function setters.rect(widget, props)
    widget.texture:SetColorTexture(color(props.color, THEME.rect))
end

function Toolkit:setProps(widget, props)
    if not live(widget) then return end
    if type(props) ~= "table" then props = {} end
    setters[widget.kind](widget, props)
end

function Toolkit:setRect(widget, x, y, width, height)
    if not live(widget) then return end
    x, y = plainNumber(x), plainNumber(y)
    width, height = plainNumber(width), plainNumber(height)
    if not (x and y and width and height) then return end
    if width < 0 then width = 0 end
    if height < 0 then height = 0 end
    local frame = widget.frame
    frame:ClearAllPoints()
    frame:SetPoint("TOPLEFT", widget.root.content, "TOPLEFT", x, -y)
    frame:SetSize(width, height)
    -- A zero-sized FontString is unbounded in the client, so an empty box is simply hidden.
    if width <= 0 or height <= 0 then frame:Hide() else frame:Show() end
    if widget.kind == "check" then
        -- The tick box sits on the first line; the whole row is clickable.
        local box = THEME.checkBox
        local offset = height < box * 2 and floor((height - box) / 2) or 0
        if offset < 0 then offset = 0 end
        widget.button:ClearAllPoints()
        widget.button:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -offset)
        widget.button:SetHitRectInsets(0, -max(width - box, 0), -offset, -max(height - box - offset, 0))
        widget.fontString:SetWordWrap(height >= THEME.textSize * 2.2)
    end
end

function Toolkit:on(widget, event, fn)
    if not live(widget) then return end
    if event ~= "toggle" and event ~= "click" then
        error("on: unknown event '" .. tostring(event) .. "'", 2)
    end
    if fn ~= nil and type(fn) ~= "function" then error("on: handler must be a function", 2) end
    widget.handlers[event] = fn
    if widget.kind == "check" or event ~= "click" or widget.scripted then return end
    -- Any other widget becomes clickable the first time someone listens for "click".
    local toolkit = self
    widget.scripted = true
    widget.frame:EnableMouse(true)
    widget.frame:SetScript("OnMouseUp", function(_, mouseButton)
        if not live(widget) or mouseButton ~= "LeftButton" then return end
        local handler = widget.handlers.click
        if handler then safeCall(toolkit, "click handler", handler) end
    end)
end

local resetters = {}

function resetters.text(widget)
    widget.fontString:SetText("")
end

function resetters.bar(widget)
    widget.frame:SetMinMaxValues(0, 1)
    widget.frame:SetValue(0)
    widget.fontString:SetText("")
end

function resetters.check(widget)
    widget.button:SetScript("OnClick", nil)
    widget.checked = false
    widget.button:SetChecked(false)
    widget.button:SetHitRectInsets(0, 0, 0, 0)
    widget.mark:Hide()
    widget.fontString:SetText("")
end

function resetters.icon(widget)
    widget.texture:SetTexture(nil)
end

function resetters.rect(widget)
    widget.texture:SetColorTexture(color(nil, THEME.rect))
end

function Toolkit:release(widget)
    if not live(widget) then return end
    local frame = widget.frame
    frame:Hide()
    frame:ClearAllPoints()
    for i = 1, #FRAME_SCRIPTS do
        frame:SetScript(FRAME_SCRIPTS[i], nil)
    end
    frame:EnableMouse(false)
    resetters[widget.kind](widget)
    frame:SetParent(self.limbo)
    widget.root.widgets[widget] = nil
    widget.root = nil
    widget.key = nil
    widget.handlers = {}
    widget.scripted = nil
    widget.fontSize = nil
    widget.released = true
    self.liveWidgets = self.liveWidgets - 1
    local pool = self.pools[widget.kind]
    pool[#pool + 1] = widget
end

-- measuring -------------------------------------------------------------------------------

local function estimate(text, size, maxWidth)
    local width = #text * size * 0.55
    local lines = 1
    if maxWidth and maxWidth > 0 and width > maxWidth then
        lines = ceil(width / maxWidth)
        width = maxWidth
    end
    return width, lines * size * 1.2
end

function Toolkit:_measurer(wrapped)
    local field = wrapped and "measureWrapped" or "measureSingle"
    local fontString = self[field]
    if not fontString then
        -- Two FontStrings: the single line one never gets a width, so it is never clipped.
        fontString = self.limbo:CreateFontString(nil, "ARTWORK")
        fontString:SetWordWrap(wrapped)
        fontString:SetJustifyH("LEFT")
        self[field] = fontString
    end
    return fontString
end

-- Size of `text` at font `size`. maxWidth nil measures a single line; otherwise the text wraps
-- at maxWidth. Returns whole UI units, rounded up so the measured box never clips the text.
function Toolkit:measureText(text, size, maxWidth)
    text = displayText(text)
    size = plainNumber(size) or THEME.textSize
    maxWidth = plainNumber(maxWidth)
    if maxWidth and maxWidth < 1 then maxWidth = 1 end
    if text == "" then return 0, ceil(size) end

    local key = string.format("%.2f|%.2f|", size, maxWidth or -1) .. text
    local cached = self.measureCache[key]
    if cached then return cached[1], cached[2] end

    local fontString = self:_measurer(maxWidth ~= nil)
    applyFont(fontString, size)
    if maxWidth then fontString:SetWidth(maxWidth) end
    fontString:SetText(text)
    local width, height
    if maxWidth then
        if fontString.GetWrappedWidth then width = plainNumber(fontString:GetWrappedWidth()) end
        if not width or width <= 0 then width = plainNumber(fontString:GetStringWidth()) end
        if width and width > maxWidth then width = maxWidth end
    else
        if fontString.GetUnboundedStringWidth then
            width = plainNumber(fontString:GetUnboundedStringWidth())
        end
        if not width or width <= 0 then width = plainNumber(fontString:GetStringWidth()) end
    end
    height = plainNumber(fontString:GetStringHeight())
    fontString:SetText("")
    if not width or width <= 0 or not height or height <= 0 then
        width, height = estimate(text, size, maxWidth)
    end
    width, height = ceil(width), ceil(height)
    if maxWidth then width = min(width, ceil(maxWidth)) end

    if self.measureCount >= 512 then
        self.measureCache, self.measureCount = {}, 0
    end
    self.measureCache[key] = { width, height }
    self.measureCount = self.measureCount + 1
    return width, height
end

-- scheduling ------------------------------------------------------------------------------

-- Run fn once on the next frame. Any number of schedule() calls before that frame share one
-- timer, and the same function scheduled twice runs once.
function Toolkit:schedule(fn)
    if type(fn) ~= "function" then error("schedule: fn must be a function", 2) end
    if self.queued[fn] then return end
    self.queued[fn] = true
    self.queue[#self.queue + 1] = fn
    if self.flushPending then return end
    self.flushPending = true
    local timer = C_Timer
    if timer and timer.After then
        timer.After(0, self.flush)
    else
        local ticker = self.ticker
        if not ticker then
            ticker = CreateFrame("Frame", nil, UIParent)
            self.ticker = ticker
        end
        ticker:SetScript("OnUpdate", function(frame)
            frame:SetScript("OnUpdate", nil)
            self:_flush()
        end)
    end
end

function Toolkit:_flush()
    if not self.flushPending then return end
    local queue = self.queue
    self.queue, self.queued, self.flushPending = {}, {}, false   -- callbacks may schedule again
    for i = 1, #queue do
        safeCall(self, "scheduled update", queue[i])
    end
end

-- addon-side controls (not part of the renderer contract) ---------------------------------

function Toolkit:getRoot(panelId)
    return self.roots[panelId]
end

-- locked: true or false. panelId nil applies to every live root.
function Toolkit:setLocked(panelId, locked)
    locked = locked == true
    if panelId ~= nil then
        self:_prefs(panelId).locked = locked
        local root = self.roots[panelId]
        if root then self:_applyLock(root) end
        return
    end
    for _, root in pairs(self.roots) do
        root.prefs.locked = locked
        self:_applyLock(root)
    end
end

function Toolkit:setShown(panelId, shown)
    local hidden = shown ~= true
    if panelId ~= nil then
        self:_prefs(panelId).hidden = hidden
        local root = self.roots[panelId]
        if root then self:_applyShown(root) end
        return
    end
    for _, root in pairs(self.roots) do
        root.prefs.hidden = hidden
        self:_applyShown(root)
    end
end

function Toolkit:isShown(panelId)
    return self:_prefs(panelId).hidden ~= true
end

function Toolkit:destroyRootById(panelId)
    local root = self.roots[panelId]
    if root then self:destroyRoot(root) end
end

function Toolkit:destroyAll()
    local roots = {}
    for _, root in pairs(self.roots) do roots[#roots + 1] = root end
    for i = 1, #roots do self:destroyRoot(roots[i]) end
    self.queue, self.queued = {}, {}
end
