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
--   * The look is the game's own: tooltip border, Friz Quadrata with the standard drop shadow,
--     UI-StatusBar fills, the options-menu slider track. Borders are cut by hand from the
--     client's backdrop files (no BackdropTemplate, no atlases); every file path here is also
--     used by another addon installed in the Forever client.
local _, ns = ...
local Addon = ns.FrameCraft.Addon

local Toolkit = {}
Toolkit.__index = Toolkit
Addon.NativeToolkit = Toolkit

local floor, ceil, max, min = math.floor, math.ceil, math.max, math.min
local plainNumber = Addon.plainNumber
local displayText = Addon.displayText

local KINDS = { text = true, bar = true, check = true, icon = true, rect = true, timer = true,
    unitbar = true, slider = true }
local TIMER_TICK = 0.1        -- seconds between timer refreshes (FatCooldowns runs at 10Hz)

local THEME = {
    titleHeight = 22,
    textSize = 12,
    titleSize = 12,
    barTextSize = 11,
    checkBox = 16,
    checkGap = 6,
    -- Opaque, so world text never shows through; the tint is the game's tooltip navy
    -- (TOOLTIP_DEFAULT_BACKGROUND_COLOR) laid over black.
    background = { 0.07, 0.07, 0.14, 1 },
    titleRule = { 1.00, 0.82, 0.00, 0.30 },      -- divider under the title
    borderUnlocked = { 1.00, 0.82, 0.00, 1 },    -- gold: the window can be dragged
    borderLocked = { 0.62, 0.62, 0.62, 1 },      -- the tooltip's own silver grey
    windowBorder = "Interface\\Tooltips\\UI-Tooltip-Border",
    windowBorderSize = 16,
    windowBorderOutset = 4,                      -- the drawn line sits just outside the frame
    title = { 1.00, 0.82, 0.00, 1 },
    text = { 1, 1, 1, 1 },
    shadow = { 0, 0, 0, 1 },                     -- every Blizzard font object has this shadow
    bar = { 0.15, 0.45, 0.95, 1 },
    barBackground = { 0, 0, 0, 0.55 },
    barBackdrop = 0.25,                          -- bar backing: the fill colour at this strength
    outline = { 0, 0, 0, 1 },                    -- 1px frame around bars and item icons
    rect = { 1, 1, 1, 0.12 },
    barTexture = "Interface\\TargetingFrame\\UI-StatusBar",
    checkBoxTexture = "Interface\\Buttons\\UI-CheckBox-Up",
    checkPushedTexture = "Interface\\Buttons\\UI-CheckBox-Down",
    sliderThumb = "Interface\\Buttons\\UI-SliderBar-Button-Horizontal",
    sliderThumbWidth = 32,
    sliderThumbHeight = 32,
    sliderTrack = 17,                            -- OptionsSliderTemplate's track height
    sliderBorder = "Interface\\Buttons\\UI-SliderBar-Border",
    sliderBackground = "Interface\\Buttons\\UI-SliderBar-Background",
    sliderBorderSize = 8,
    checkMarkTexture = "Interface\\Buttons\\UI-CheckBox-Check",
    checkHighlightTexture = "Interface\\Buttons\\UI-CheckBox-Highlight",
    fallbackFont = "Fonts\\FRIZQT__.TTF",
}

-- Where each piece sits in a backdrop edge file (eight 16px cells side by side; the top and
-- bottom edges are stored on their side). SetTexCoord's eight-number form: upper left, lower
-- left, upper right, lower right. Same table as the client's Backdrop.lua, stretched not tiled.
local EDGE_START, EDGE_END = 0.0625, 0.9375
local EDGE_UV = {
    topLeft = { 0.5078125, EDGE_START, 0.5078125, EDGE_END, 0.6171875, EDGE_START, 0.6171875, EDGE_END },
    topRight = { 0.6328125, EDGE_START, 0.6328125, EDGE_END, 0.7421875, EDGE_START, 0.7421875, EDGE_END },
    bottomLeft = { 0.7578125, EDGE_START, 0.7578125, EDGE_END, 0.8671875, EDGE_START, 0.8671875, EDGE_END },
    bottomRight = { 0.8828125, EDGE_START, 0.8828125, EDGE_END, 0.9921875, EDGE_START, 0.9921875, EDGE_END },
    top = { 0.2578125, EDGE_END, 0.3671875, EDGE_END, 0.2578125, EDGE_START, 0.3671875, EDGE_START },
    bottom = { 0.3828125, EDGE_END, 0.4921875, EDGE_END, 0.3828125, EDGE_START, 0.4921875, EDGE_START },
    left = { 0.0078125, EDGE_START, 0.0078125, EDGE_END, 0.1171875, EDGE_START, 0.1171875, EDGE_END },
    right = { 0.1328125, EDGE_START, 0.1328125, EDGE_END, 0.2421875, EDGE_START, 0.2421875, EDGE_END },
}
local EDGE_PIECES = { "topLeft", "topRight", "bottomLeft", "bottomRight", "top", "bottom", "left", "right" }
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
    -- The one-pixel drop shadow of GameFontNormal and friends; without it text looks pasted on.
    fontString:SetShadowOffset(1, -1)
    fontString:SetShadowColor(color(nil, THEME.shadow))
    return size
end

-- A backdrop border cut from an edge file: eight textures owned by `owner` around the region
-- `frame`, the box `outset` pixels outside it on every side, corners `size` pixels square.
-- Returns the pieces for tinting.
local function edgeBorder(owner, frame, layer, file, size, outset)
    local pieces = {}
    for i = 1, #EDGE_PIECES do
        local name = EDGE_PIECES[i]
        local texture = owner:CreateTexture(nil, layer)
        texture:SetTexture(file)
        local uv = EDGE_UV[name]
        texture:SetTexCoord(uv[1], uv[2], uv[3], uv[4], uv[5], uv[6], uv[7], uv[8])
        pieces[name] = texture
        pieces[i] = texture
    end
    local p = pieces
    p.topLeft:SetPoint("TOPLEFT", frame, "TOPLEFT", -outset, outset)
    p.topRight:SetPoint("TOPRIGHT", frame, "TOPRIGHT", outset, outset)
    p.bottomLeft:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", -outset, -outset)
    p.bottomRight:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", outset, -outset)
    for i = 1, 4 do pieces[i]:SetSize(size, size) end
    p.top:SetPoint("TOPLEFT", p.topLeft, "TOPRIGHT", 0, 0)
    p.top:SetPoint("BOTTOMRIGHT", p.topRight, "BOTTOMLEFT", 0, 0)
    p.bottom:SetPoint("BOTTOMLEFT", p.bottomLeft, "BOTTOMRIGHT", 0, 0)
    p.bottom:SetPoint("TOPRIGHT", p.bottomRight, "TOPLEFT", 0, 0)
    p.left:SetPoint("TOPLEFT", p.topLeft, "BOTTOMLEFT", 0, 0)
    p.left:SetPoint("BOTTOMRIGHT", p.bottomLeft, "TOPRIGHT", 0, 0)
    p.right:SetPoint("TOPRIGHT", p.topRight, "BOTTOMRIGHT", 0, 0)
    p.right:SetPoint("BOTTOMLEFT", p.bottomRight, "TOPLEFT", 0, 0)
    return pieces
end

local function tint(textures, r, g, b, a)
    for i = 1, #textures do textures[i]:SetVertexColor(r, g, b, a) end
end

-- A crisp one-pixel line just outside `frame`, as around unit bars and action buttons.
local function outline(frame, layer)
    local r, g, b, a = color(nil, THEME.outline)
    local lines = {}
    for i = 1, 4 do
        local texture = frame:CreateTexture(nil, layer)
        texture:SetColorTexture(r, g, b, a)
        lines[i] = texture
    end
    lines[1]:SetPoint("BOTTOMLEFT", frame, "TOPLEFT", -1, 0)       -- top
    lines[1]:SetPoint("BOTTOMRIGHT", frame, "TOPRIGHT", 1, 0)
    lines[1]:SetHeight(1)
    lines[2]:SetPoint("TOPLEFT", frame, "BOTTOMLEFT", -1, 0)       -- bottom
    lines[2]:SetPoint("TOPRIGHT", frame, "BOTTOMRIGHT", 1, 0)
    lines[2]:SetHeight(1)
    lines[3]:SetPoint("TOPRIGHT", frame, "TOPLEFT", 0, 0)          -- left
    lines[3]:SetPoint("BOTTOMRIGHT", frame, "BOTTOMLEFT", 0, 0)
    lines[3]:SetWidth(1)
    lines[4]:SetPoint("TOPLEFT", frame, "TOPRIGHT", 0, 0)          -- right
    lines[4]:SetPoint("BOTTOMLEFT", frame, "BOTTOMRIGHT", 0, 0)
    lines[4]:SetWidth(1)
    return lines
end

local function showAll(regions, shown)
    for i = 1, #regions do regions[i]:SetShown(shown) end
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
-- opts.readTimer(key) -> the state of a timer key (Addon.Timers.read); timer widgets show
--                        "unknown" without it.
-- opts.readUnit(key)  -> the values behind a unit bar key (Addon.Timers.readUnit).
function Toolkit.new(opts)
    opts = opts or {}
    local self = setmetatable({}, Toolkit)
    self.prefsFor = opts.prefs
    self.onError = opts.onError
    self.readTimer = opts.readTimer
    self.readUnit = opts.readUnit
    self.timerWidgets = {}         -- live timer widgets, refreshed by one shared ticker
    self.timerCount = 0
    self.localPrefs = {}
    self.roots = {}                -- panelId -> live root
    self.rootPool = {}
    self.pools, self.built = {}, { root = 0 }
    for kind in pairs(KINDS) do
        self.pools[kind] = {}
        self.built[kind] = 0
    end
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

    -- Divider under the title, inset like the content.
    local titleRule = frame:CreateTexture(nil, "BORDER")
    titleRule:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, -(THEME.titleHeight - 1))
    titleRule:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -8, -(THEME.titleHeight - 1))
    titleRule:SetHeight(1)
    titleRule:SetColorTexture(color(nil, THEME.titleRule))

    -- The tooltip border, drawn around (not inside) the frame so no size changes.
    local edges = edgeBorder(frame, frame, "BORDER", THEME.windowBorder, THEME.windowBorderSize,
        THEME.windowBorderOutset)
    tint(edges, color(nil, THEME.borderUnlocked))

    local title = frame:CreateFontString(nil, "OVERLAY")
    applyFont(title, THEME.titleSize)
    title:SetPoint("TOPLEFT", frame, "TOPLEFT", 9, 0)
    title:SetPoint("BOTTOMRIGHT", frame, "TOPRIGHT", -9, -(THEME.titleHeight - 1))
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
    tint(root.edges, color(nil, locked and THEME.borderLocked or THEME.borderUnlocked))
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
    local lines = outline(frame, "BORDER")
    local fontString = frame:CreateFontString(nil, "OVERLAY")
    applyFont(fontString, THEME.barTextSize)
    fontString:SetPoint("LEFT", frame, "LEFT", 4, 0)
    fontString:SetPoint("RIGHT", frame, "RIGHT", -4, 0)
    fontString:SetJustifyH("CENTER")
    fontString:SetWordWrap(false)
    return { frame = frame, fontString = fontString, background = background, outline = lines }
end

-- Fill colour and the dark backing in the same hue, as on the game's unit and skill bars.
-- Only plain colours from the panel reach here, never a game value.
local function paintBar(widget, value)
    local r, g, b, a = color(value, THEME.bar)
    widget.frame:SetStatusBarColor(r, g, b, a)
    local k = THEME.barBackdrop
    widget.background:SetColorTexture(r * k, g * k, b * k, 1)
end

-- A timer is a bar of its own pool, so a bar the game animates from a duration object is
-- never handed out again as a plain bar. Its fake duration draws "full" and "empty" through
-- the same SetTimerDuration call, which replaces whatever timer ran before.
function builders.timer(self)
    local widget = builders.bar(self)
    local util = C_DurationUtil
    if util and util.CreateDuration then
        local ok, fake = pcall(util.CreateDuration)
        if ok then widget.fake = fake end
    end
    return widget
end

-- A unit bar is a bar of its own pool too: it may hold secret values, which a plain bar's
-- setter would never be handed.
function builders.unitbar(self)
    return builders.bar(self)
end

function builders.check(self)
    local frame = CreateFrame("Frame", nil, self.limbo)
    local box = THEME.checkBox
    local button = CreateFrame("CheckButton", nil, frame)
    button:SetSize(box, box)
    button:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    -- The box as the button's own normal and pushed art, so the client swaps in the pressed
    -- box while the mouse is down (as the Spy addon does on this client, also without a template).
    button:SetNormalTexture(THEME.checkBoxTexture)
    button:SetPushedTexture(THEME.checkPushedTexture)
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
    local lines = outline(frame, "BORDER")      -- shown for item icons only
    showAll(lines, false)
    -- The client's own swipe and countdown numbers, for an icon with a timer key. Its timer
    -- text copes with secret times (FatCooldowns TRICKS.md section 1).
    local cooldown = CreateFrame("Cooldown", nil, frame, "CooldownFrameTemplate")
    cooldown:SetAllPoints(texture)
    if cooldown.SetDrawEdge then cooldown:SetDrawEdge(false) end
    if cooldown.SetHideCountdownNumbers then cooldown:SetHideCountdownNumbers(false) end
    cooldown:Hide()
    return { frame = frame, texture = texture, outline = lines, cooldown = cooldown }
end

-- A horizontal native Slider on the options menu's own track (OptionsSliderTemplate's
-- backdrop: UI-SliderBar border and background, insets 3 and 6). The thumb is the client's
-- slider button.
function builders.slider(self)
    local frame = CreateFrame("Frame", nil, self.limbo)
    local size = THEME.sliderBorderSize
    -- An empty texture marks the track's box; the art hangs off it, below the Slider child.
    local track = frame:CreateTexture(nil, "BACKGROUND")
    track:SetPoint("LEFT", frame, "LEFT", 0, 0)
    track:SetPoint("RIGHT", frame, "RIGHT", 0, 0)
    track:SetHeight(THEME.sliderTrack)
    local fill = frame:CreateTexture(nil, "BACKGROUND")
    fill:SetTexture(THEME.sliderBackground)
    fill:SetPoint("TOPLEFT", track, "TOPLEFT", 3, -6)
    fill:SetPoint("BOTTOMRIGHT", track, "BOTTOMRIGHT", -3, 6)
    edgeBorder(frame, track, "BORDER", THEME.sliderBorder, size, 0)
    local slider = CreateFrame("Slider", nil, frame)
    slider:SetAllPoints(frame)
    slider:SetOrientation("HORIZONTAL")
    slider:SetThumbTexture(THEME.sliderThumb)
    local thumb = slider:GetThumbTexture()
    if thumb then thumb:SetSize(THEME.sliderThumbWidth, THEME.sliderThumbHeight) end
    slider:SetMinMaxValues(0, 1)
    slider:SetValue(0)
    slider:EnableMouse(true)
    return { frame = frame, slider = slider, track = track }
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

-- Dragging only records the value; it is handed to the "change" handler when the mouse button
-- comes up, so a slider feeding a query does not re-run it on every step of a drag. Values the
-- toolkit sets itself (widget.setting) are ignored. Armed on every create because release()
-- clears the scripts.
local function armSlider(toolkit, widget)
    local slider = widget.slider
    widget.pending = nil
    slider:SetScript("OnValueChanged", function(_, value)
        if not live(widget) or widget.setting then return end
        widget.pending = plainNumber(value)
    end)
    slider:SetScript("OnMouseUp", function()
        if not live(widget) then return end
        local value = widget.pending
        widget.pending = nil
        if value == nil then return end
        local handler = widget.handlers.change
        if handler then safeCall(toolkit, "change handler", handler, value) end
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
    if kind == "slider" then armSlider(self, widget) end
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
    paintBar(widget, props.color)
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

local PORTRAIT_REFRESH = 2   -- seconds between portrait redraws (the client renders a 3D head)

-- The game's own portrait of a unit, drawn by the client into the texture.
local function drawPortrait(widget)
    local texture, unit = widget.texture, widget.portraitUnit
    local draw = SetPortraitTexture
    local ok = type(draw) == "function" and pcall(draw, texture, unit)
    if ok then
        texture:SetTexCoord(0, 1, 0, 1)
    else
        texture:SetTexture(ICONS.question)
        texture:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    end
    local _, now = pcall(GetTime)
    widget.portraitAt = plainNumber(now) or 0
end

-- Drop an icon's countdown (also on a pooled icon that another component drew with one).
local function clearIconTimer(widget)
    local cooldown = widget.cooldown
    if cooldown.Clear then cooldown:Clear() end
    cooldown:Hide()
    widget.timerKey, widget.timerStatus = nil, nil
end

-- Bring an icon's countdown up to date from its timer key. The duration object goes straight
-- to the Cooldown frame, which takes secrets; plain times are the fallback. Re-read on every
-- tick, as a timer can restart or end early.
function Toolkit:_applyIconTimer(widget)
    local cooldown, state = widget.cooldown, nil
    local read = self.readTimer
    if read and widget.timerKey then
        local ok, result = pcall(read, widget.timerKey)
        if ok and type(result) == "table" then state = result end
    end
    local status = state and state.status or "unknown"
    if status == "running" then
        local shown = state.duration ~= nil and cooldown.SetCooldownFromDurationObject ~= nil
            and pcall(cooldown.SetCooldownFromDurationObject, cooldown, state.duration, true)
        if shown then
            widget.timerStatus = "native"
        else
            local remaining, total = plainNumber(state.remaining), plainNumber(state.total)
            local _, now = pcall(GetTime)
            now = plainNumber(now)
            shown = remaining ~= nil and total ~= nil and total > 0 and now ~= nil
                and pcall(cooldown.SetCooldown, cooldown, now - (total - remaining), total)
            if shown then widget.timerStatus = "plain" end
        end
        if shown then
            cooldown:Show()
            return
        end
        status = "unknown"
    end
    if cooldown.Clear then cooldown:Clear() end
    cooldown:Hide()
    widget.timerStatus = status == "unknown" and "unknown" or "ready"
end

function setters.icon(widget, props, toolkit)
    local texture = widget.texture
    local key = props.timer
    if type(key) ~= "string" or key == "" then key = nil end
    if key ~= widget.timerKey then clearIconTimer(widget) end
    local unit = props.portrait
    if type(unit) == "string" then
        local valid = Addon.Timers and Addon.Timers.validUnit
        widget.portraitUnit = (valid and valid(unit)) and unit or "player"
        showAll(widget.outline, false)
        drawPortrait(widget)
        toolkit:_watchTimer(widget)
        return
    end
    widget.portraitUnit = nil
    if key then
        widget.timerKey = key
        local cooldown = widget.cooldown
        -- Buffs darken as they run out; cooldowns brighten as they come back.
        if cooldown.SetReverse then cooldown:SetReverse(string.sub(key, 1, 5) == "aura:") end
        local countdown = cooldown.GetCountdownFontString and cooldown:GetCountdownFontString()
        local size = plainNumber(props.size) or 24
        if countdown then
            pcall(countdown.SetFont, countdown, STANDARD_TEXT_FONT or THEME.fallbackFont,
                max(8, min(16, floor(size * 0.4))), "OUTLINE")
        end
        toolkit:_watchTimer(widget)
        toolkit:_applyIconTimer(widget)
    else
        toolkit:_unwatchTimer(widget)
    end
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
    showAll(widget.outline, cropped)            -- item art gets a frame; coin glyphs do not
    if cropped then
        texture:SetTexCoord(0.07, 0.93, 0.07, 0.93)   -- trim the built-in icon border
    else
        texture:SetTexCoord(0, 1, 0, 1)
    end
end

function setters.slider(widget, props)
    local slider = widget.slider
    local low = plainNumber(props.min) or 0
    local high = plainNumber(props.max) or low + 1
    if high <= low then high = low + 1 end
    local step = plainNumber(props.step) or 0
    widget.setting = true
    slider:SetMinMaxValues(low, high)
    slider:SetValueStep(step > 0 and step or (high - low) / 100)
    if slider.SetObeyStepOnDrag then slider:SetObeyStepOnDrag(step > 0) end
    -- Mid-drag the thumb stays where the player holds it.
    if widget.pending == nil then slider:SetValue(plainNumber(props.value) or low) end
    widget.setting = false
end

function setters.rect(widget, props)
    widget.texture:SetColorTexture(color(props.color, THEME.rect))
end

-- timers ----------------------------------------------------------------------------------

local function enumValue(group, name, fallback)
    local enum = Enum and Enum[group]
    local value = enum and enum[name]
    if type(value) == "number" then return value end
    return fallback
end

-- Plain seconds as "4m 09s"; the same words as @Duration.
local function plainDuration(seconds)
    local fns = ns.FrameCraft.Functions
    if fns and fns.Duration then return fns.Duration({ seconds = math.ceil(seconds) }) end
    return tostring(math.ceil(seconds)) .. "s"
end

-- Draw the bar from a duration object, real or fake. False when the client cannot.
local function runTimer(widget, duration, fill)
    local frame = widget.frame
    if not (duration and frame.SetTimerDuration) then return false end
    local direction = fill and enumValue("StatusBarTimerDirection", "ElapsedTime", 0)
        or enumValue("StatusBarTimerDirection", "RemainingTime", 1)
    local ok = pcall(frame.SetTimerDuration, frame, duration,
        enumValue("StatusBarInterpolation", "Immediate", 0), direction)
    return ok
end

-- A bar that stays full (fill false) or empty (fill true): a fake timer far longer than any
-- session, started now (FatCooldowns TRICKS.md section 1).
local function holdBar(widget, full)
    local fake = widget.fake
    if fake and fake.SetTimeFromStart then
        local _, now = pcall(GetTime)
        if plainNumber(now) and pcall(fake.SetTimeFromStart, fake, now, 1e6)
            and runTimer(widget, fake, not full) then
            return
        end
    end
    widget.frame:SetMinMaxValues(0, 1)
    widget.frame:SetValue(full and 1 or 0)
end

-- Bring one timer widget up to date. The state's duration object goes to the status bar and
-- its remaining time to SetFormattedText, both of which take secrets; nothing here compares,
-- adds or prints a value that might be secret.
function Toolkit:_applyTimer(widget)
    local state
    local read = self.readTimer
    if read then
        local ok, result = pcall(read, widget.timerKey)
        if ok and type(result) == "table" then state = result end
    end
    local status = state and state.status or "unknown"
    local fontString = widget.fontString
    if status == "ready" or status == "steady" then
        holdBar(widget, true)
        fontString:SetText(status == "ready" and "Ready" or "")
        widget.timerStatus = status
        return
    end
    if status ~= "running" then
        holdBar(widget, false)
        fontString:SetText("--")
        widget.timerStatus = "unknown"
        return
    end
    local remaining, total = plainNumber(state.remaining), plainNumber(state.total)
    if runTimer(widget, state.duration, state.fill == true) then
        widget.timerStatus = "native"
    elseif remaining and total and total > 0 then
        widget.frame:SetMinMaxValues(0, total)
        widget.frame:SetValue(state.fill and total - remaining or remaining)
        widget.timerStatus = "plain"
    else
        holdBar(widget, false)
        widget.timerStatus = "unknown"
    end
    if remaining then
        fontString:SetText(plainDuration(remaining))
    elseif state.duration and pcall(function()
            fontString:SetFormattedText("%.0fs", state.duration:GetRemainingDuration())
        end) then
        -- the client formats the hidden seconds
    else
        fontString:SetText("--")
    end
end

-- Bring one unit bar up to date. The values may be secret: they go only to SetMinMaxValues,
-- SetValue and SetFormattedText, which take secrets; plain values are written as text here.
function Toolkit:_applyUnit(widget)
    local state
    local read = self.readUnit
    if read then
        local ok, result = pcall(read, widget.timerKey)
        if ok and type(result) == "table" then state = result end
    end
    local frame, fontString = widget.frame, widget.fontString
    if not state or state.status ~= "known" then
        frame:SetMinMaxValues(0, 1)
        frame:SetValue(0)
        fontString:SetText("--")
        widget.timerStatus = "unknown"
        return
    end
    local value, top = state.value, state.max
    local plainValue, plainMax = plainNumber(value), plainNumber(top)
    if plainValue and plainMax then
        if plainMax < 1 then plainMax = 1 end
        frame:SetMinMaxValues(0, plainMax)
        frame:SetValue(min(max(plainValue, 0), plainMax))
        local int = ns.FrameCraft.Util.int
        fontString:SetText(int(plainValue) .. " / " .. int(plainMax))
        widget.timerStatus = "plain"
        return
    end
    local shown = pcall(frame.SetMinMaxValues, frame, 0, top) and pcall(frame.SetValue, frame, value)
    if not shown then
        frame:SetMinMaxValues(0, 1)
        frame:SetValue(0)
        fontString:SetText("--")
        widget.timerStatus = "unknown"
        return
    end
    widget.timerStatus = "native"
    if not pcall(fontString.SetFormattedText, fontString, "%d / %d", value, top) then
        fontString:SetText("")
    end
end

function Toolkit:_applyLive(widget)
    if widget.kind == "icon" then
        local _, now = pcall(GetTime)
        now = plainNumber(now)
        if widget.portraitUnit and now and now - (widget.portraitAt or 0) >= PORTRAIT_REFRESH then
            drawPortrait(widget)
        end
        if widget.timerKey then self:_applyIconTimer(widget) end
    elseif widget.kind == "unitbar" then
        self:_applyUnit(widget)
    else
        self:_applyTimer(widget)
    end
end

function Toolkit:_tickTimers()
    for widget in pairs(self.timerWidgets) do
        if live(widget) then
            self:_applyLive(widget)
        else
            self.timerWidgets[widget] = nil
        end
    end
end

function Toolkit:_watchTimer(widget)
    if not self.timerWidgets[widget] then
        self.timerWidgets[widget] = true
        self.timerCount = self.timerCount + 1
    end
    if self.timerTicker or not (C_Timer and C_Timer.NewTicker) then return end
    self.timerTicker = C_Timer.NewTicker(TIMER_TICK, function()
        safeCall(self, "timer refresh", self._tickTimers, self)
    end)
end

function Toolkit:_unwatchTimer(widget)
    if not self.timerWidgets[widget] then return end
    self.timerWidgets[widget] = nil
    self.timerCount = self.timerCount - 1
    if self.timerCount <= 0 and self.timerTicker then
        self.timerCount = 0
        self.timerTicker:Cancel()
        self.timerTicker = nil
    end
end

-- Counts for /framecraft status: how each live timer (kind "timer", the default) or unit bar
-- (kind "unitbar") is drawn. Plain numbers only.
function Toolkit:timerReport(kind)
    kind = kind or "timer"
    local report = { total = 0, native = 0, plain = 0, ready = 0, unknown = 0 }
    for widget in pairs(self.timerWidgets) do
        if live(widget) and widget.kind == kind then
            report.total = report.total + 1
            local status = widget.timerStatus or "unknown"
            report[status] = (report[status] or 0) + 1
        end
    end
    return report
end

function setters.timer(widget, props, toolkit)
    local fontString = widget.fontString
    paintBar(widget, props.color)
    if widget.fontSize ~= THEME.barTextSize then
        applyFont(fontString, THEME.barTextSize)
        widget.fontSize = THEME.barTextSize
    end
    local key = props.timer
    widget.timerKey = type(key) == "string" and key or nil
    toolkit:_watchTimer(widget)
    toolkit:_applyTimer(widget)
end

function setters.unitbar(widget, props, toolkit)
    local fontString = widget.fontString
    paintBar(widget, props.color)
    if widget.fontSize ~= THEME.barTextSize then
        applyFont(fontString, THEME.barTextSize)
        widget.fontSize = THEME.barTextSize
    end
    local key = props.unit
    widget.timerKey = type(key) == "string" and key or nil
    toolkit:_watchTimer(widget)
    toolkit:_applyUnit(widget)
end

function Toolkit:setProps(widget, props)
    if not live(widget) then return end
    if type(props) ~= "table" then props = {} end
    setters[widget.kind](widget, props, self)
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
    if event ~= "toggle" and event ~= "click" and event ~= "change" then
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

function resetters.slider(widget)
    widget.slider:SetScript("OnValueChanged", nil)
    widget.slider:SetScript("OnMouseUp", nil)
    widget.pending = nil
end

function resetters.text(widget)
    widget.fontString:SetText("")
end

function resetters.bar(widget)
    widget.frame:SetMinMaxValues(0, 1)
    widget.frame:SetValue(0)
    widget.fontString:SetText("")
end

function resetters.timer(widget, toolkit)
    toolkit:_unwatchTimer(widget)
    widget.timerKey, widget.timerStatus = nil, nil
    holdBar(widget, false)
    widget.fontString:SetText("")
end

function resetters.unitbar(widget, toolkit)
    toolkit:_unwatchTimer(widget)
    widget.timerKey, widget.timerStatus = nil, nil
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

function resetters.icon(widget, toolkit)
    widget.portraitUnit = nil
    clearIconTimer(widget)
    toolkit:_unwatchTimer(widget)
    widget.texture:SetTexture(nil)
    showAll(widget.outline, false)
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
    resetters[widget.kind](widget, self)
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
