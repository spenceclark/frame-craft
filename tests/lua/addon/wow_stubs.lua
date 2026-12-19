-- Minimal, strict stand-ins for the WoW API the FrameCraft addon uses.
--
-- Loaded before the addon files by the `-- load:` header of the addon Lua tests (and by the
-- Python tests through LuaHost.load_file). Strict on purpose: a method the real client does
-- not have on that widget type is simply missing here, so calling it fails the test; script
-- names are checked per frame type; unknown events raise like they do in the client.
-- Everything is reachable through the global table WowStubs.
local W = {}
WowStubs = W

local ceil = math.ceil

W.SCREEN_WIDTH, W.SCREEN_HEIGHT = 1024, 768
W.frames = {}                      -- every frame ever created, in order
W.regions = {}                     -- every texture and font string ever created

local POINTS = {
    TOPLEFT = true, TOP = true, TOPRIGHT = true, LEFT = true, CENTER = true, RIGHT = true,
    BOTTOMLEFT = true, BOTTOM = true, BOTTOMRIGHT = true,
}

W.knownEvents = {
    ADDON_LOADED = true, PLAYER_LOGIN = true, PLAYER_ENTERING_WORLD = true, PLAYER_MONEY = true,
    BAG_UPDATE_DELAYED = true, GET_ITEM_INFO_RECEIVED = true,
    -- Events the query catalog listens to; all reported by the Forever probe (Dec 2026).
    PLAYER_XP_UPDATE = true, PLAYER_LEVEL_UP = true, UPDATE_EXHAUSTION = true,
    PLAYER_GUILD_UPDATE = true, SKILL_LINES_CHANGED = true, CHAT_MSG_SKILL = true,
    UPDATE_FACTION = true, QUEST_LOG_UPDATE = true, UNIT_QUEST_LOG_CHANGED = true,
    UPDATE_INVENTORY_DURABILITY = true, PLAYER_EQUIPMENT_CHANGED = true,
    CURRENCY_DISPLAY_UPDATE = true, UNIT_AURA = true, PLAYER_TARGET_CHANGED = true, UNIT_PET = true,
    PLAYER_REGEN_ENABLED = true, PLAYER_REGEN_DISABLED = true, UNIT_SPELLCAST_SENT = true,
    UNIT_SPELLCAST_SUCCEEDED = true,
    SPELL_UPDATE_COOLDOWN = true, SPELLS_CHANGED = true, GROUP_ROSTER_UPDATE = true,
    UNIT_HEALTH = true, UNIT_CONNECTION = true, UPDATE_INSTANCE_INFO = true, ZONE_CHANGED = true,
    ZONE_CHANGED_NEW_AREA = true, ZONE_CHANGED_INDOORS = true,
    UNIT_STATS = true, UNIT_ATTACK_POWER = true, UNIT_RESISTANCES = true, UNIT_MAXHEALTH = true,
    UNIT_MAXPOWER = true, PLAYER_PVP_KILLS_CHANGED = true, PLAYER_PVP_RANK_CHANGED = true,
    FRIENDLIST_UPDATE = true, GUILD_ROSTER_UPDATE = true, UNIT_PET_EXPERIENCE = true,
    UNIT_HAPPINESS = true, UNIT_LEVEL = true, UPDATE_PENDING_MAIL = true, MAIL_INBOX_UPDATE = true,
}

local function number(value, what)
    if type(value) ~= "number" or value ~= value then
        error(what .. " must be a number, got " .. type(value), 3)
    end
    return value
end

-- classes ---------------------------------------------------------------------------------

local function class(parent)
    local c = {}
    c.__index = c
    if parent then setmetatable(c, { __index = parent }) end
    return c
end

local Region = class()

function Region:SetPoint(point, relativeTo, relativePoint, x, y)
    if not POINTS[point] then error("SetPoint: bad point " .. tostring(point), 2) end
    if relativeTo ~= nil and type(relativeTo) ~= "table" then
        error("SetPoint: relativeTo must be a region (use the five argument form)", 2)
    end
    if relativePoint ~= nil and not POINTS[relativePoint] then
        error("SetPoint: bad relative point " .. tostring(relativePoint), 2)
    end
    if relativeTo == self then error("SetPoint: a region cannot anchor to itself", 2) end
    self.points[#self.points + 1] = {
        point = point, relativeTo = relativeTo or self.parent,
        relativePoint = relativePoint or point,
        x = number(x or 0, "SetPoint x"), y = number(y or 0, "SetPoint y"),
    }
    self.dragLeft, self.dragTop = nil, nil
end

function Region:ClearAllPoints()
    self.points = {}
    self.dragLeft, self.dragTop = nil, nil
end

function Region:SetAllPoints(relativeTo)
    self.points = { { point = "ALL", relativeTo = relativeTo or self.parent } }
end

function Region:GetNumPoints() return #self.points end
function Region:SetSize(w, h)
    self.width, self.height = number(w, "SetSize width"), number(h, "SetSize height")
end
function Region:SetWidth(w) self.width = number(w, "SetWidth") end
function Region:SetHeight(h) self.height = number(h, "SetHeight") end
function Region:GetWidth() return self.width end
function Region:GetHeight() return self.height end
function Region:Show() self.shown = true end
function Region:Hide() self.shown = false end
function Region:SetShown(shown)
    if type(shown) ~= "boolean" then error("SetShown needs a boolean", 2) end
    self.shown = shown
end
function Region:IsShown() return self.shown end
function Region:IsVisible() return W.isVisible(self) end
function Region:SetParent(parent)
    if parent ~= nil and type(parent) ~= "table" then error("SetParent: bad parent", 2) end
    self.parent = parent
end
function Region:GetParent() return self.parent end
function Region:SetAlpha(alpha) self.alpha = number(alpha, "SetAlpha") end

local RELATIVE = {
    BOTTOMLEFT = { 0, 0 }, TOPLEFT = { 0, 1 }, CENTER = { 0.5, 0.5 }, TOP = { 0.5, 1 },
}

-- Screen position, only for a single TOPLEFT or TOP anchor against UIParent (all the addon uses
-- for windows). Anything else answers nil, like a frame that has not been laid out yet.
local function screenAnchor(self)
    if #self.points ~= 1 then return nil end
    local p = self.points[1]
    local base = RELATIVE[p.relativePoint or ""]
    if p.relativeTo ~= UIParent or not base then return nil end
    local x = base[1] * W.SCREEN_WIDTH + p.x
    local y = base[2] * W.SCREEN_HEIGHT + p.y
    if p.point == "TOPLEFT" then return x, y end
    if p.point == "TOP" then return x - (self.width or 0) / 2, y end
    return nil
end

function Region:GetLeft()
    if self.dragLeft then return self.dragLeft end
    local left = screenAnchor(self)
    return left
end

function Region:GetTop()
    if self.dragTop then return self.dragTop end
    local _, top = screenAnchor(self)
    return top
end

-- Texture
local Texture = class(Region)
function Texture:SetColorTexture(r, g, b, a)
    self.color = { number(r, "r"), number(g, "g"), number(b, "b"), number(a == nil and 1 or a, "a") }
    self.texture = nil
end
function Texture:SetTexture(value)
    local kind = type(value)
    if value ~= nil and kind ~= "string" and kind ~= "number" then
        error("SetTexture: bad texture " .. kind, 2)
    end
    self.texture = value
    self.color = nil
end
function Texture:GetTexture() return self.texture end
-- Four numbers (left, right, top, bottom) or eight (the corners: upper left, lower left, upper
-- right, lower right, each x then y), as in the client.
function Texture:SetTexCoord(...)
    local n = select("#", ...)
    if n ~= 4 and n ~= 8 then error("SetTexCoord: needs 4 or 8 numbers, got " .. n, 2) end
    local coords = {}
    for i = 1, n do coords[i] = number((select(i, ...)), "SetTexCoord " .. i) end
    self.texCoord = coords
end
function Texture:SetBlendMode(mode) self.blendMode = mode end
function Texture:SetVertexColor(r, g, b, a) self.vertexColor = { r, g, b, a } end

-- FontString
local FontString = class(Region)
local JUSTIFY_H = { LEFT = true, CENTER = true, RIGHT = true }
local JUSTIFY_V = { TOP = true, MIDDLE = true, BOTTOM = true }

function FontString:SetFont(path, size, flags)
    if type(path) ~= "string" then error("SetFont: path must be a string", 2) end
    number(size, "SetFont size")
    if flags ~= nil and type(flags) ~= "string" then error("SetFont: flags must be a string", 2) end
    if W.missingFonts[path] then return false end
    self.font, self.fontSize, self.fontFlags = path, size, flags or ""
    return true
end
function FontString:GetFont()
    if not self.font then return nil end
    return self.font, self.fontSize, self.fontFlags
end
function FontString:SetFontObject(object)
    if type(object) ~= "table" then error("SetFontObject: bad font object", 2) end
    self.font, self.fontSize, self.fontFlags = "FontObject", 12, ""
end
function FontString:SetText(text)
    if not self.font then error("FontString:SetText(): Font not set", 2) end
    if W.isSecret(text) then
        self.text = text
        return
    end
    if text ~= nil and type(text) ~= "string" and type(text) ~= "number" then
        error("SetText: bad text " .. type(text), 2)
    end
    self.text = text == nil and "" or text
end
function FontString:GetText() return self.text end
-- Secrets are allowed as arguments, as in the client; the stub keeps the format and the
-- arguments instead of formatting (a secret cannot be formatted by Lua code).
function FontString:SetFormattedText(format, ...)
    if not self.font then error("FontString:SetFormattedText(): Font not set", 2) end
    if type(format) ~= "string" then error("SetFormattedText: format must be a string", 2) end
    local args = { ... }
    for i = 1, select("#", ...) do
        if W.isSecret(args[i]) then
            self.text = W.secret()
            self.formatted = { format = format, args = args }
            return
        end
    end
    self.text = string.format(format, ...)
    self.formatted = nil
end
function FontString:SetShadowOffset(x, y)
    self.shadowOffset = { number(x, "shadow x"), number(y, "shadow y") }
end
function FontString:SetShadowColor(r, g, b, a)
    self.shadowColor = { number(r, "r"), number(g, "g"), number(b, "b"), number(a == nil and 1 or a, "a") }
end
function FontString:SetTextColor(r, g, b, a)
    self.textColor = { number(r, "r"), number(g, "g"), number(b, "b"), number(a == nil and 1 or a, "a") }
end
function FontString:SetJustifyH(value)
    if not JUSTIFY_H[value] then error("SetJustifyH: bad value " .. tostring(value), 2) end
    self.justifyH = value
end
function FontString:SetJustifyV(value)
    if not JUSTIFY_V[value] then error("SetJustifyV: bad value " .. tostring(value), 2) end
    self.justifyV = value
end
function FontString:SetWordWrap(wrap)
    if type(wrap) ~= "boolean" then error("SetWordWrap needs a boolean", 2) end
    self.wordWrap = wrap
end

-- Fixed-pitch metrics: each byte is half the font size wide, each line is the font size tall.
-- A "||" pair is one drawn character, as in the client.
local function naturalWidth(self)
    local text = type(self.text) == "string" and self.text or ""
    local _, pairsOfPipes = string.gsub(text, "||", "")
    return (#text - pairsOfPipes) * (self.fontSize or 12) * 0.5
end
local function lineCount(self)
    local width = self.width
    local natural = naturalWidth(self)
    if natural == 0 then return 0 end
    if not self.wordWrap or not width or width <= 0 or natural <= width then return 1 end
    return ceil(natural / width)
end
function FontString:GetUnboundedStringWidth() return naturalWidth(self) end
function FontString:GetStringWidth()
    local natural = naturalWidth(self)
    if self.width and self.width > 0 and natural > self.width then return self.width end
    return natural
end
function FontString:GetWrappedWidth() return FontString.GetStringWidth(self) end
function FontString:GetStringHeight() return lineCount(self) * (self.fontSize or 12) end

-- Frame
local Frame = class(Region)
Frame.scriptTypes = {
    OnEvent = true, OnUpdate = true, OnShow = true, OnHide = true, OnDragStart = true,
    OnDragStop = true, OnMouseDown = true, OnMouseUp = true, OnEnter = true, OnLeave = true,
    OnSizeChanged = true,
}

function Frame:SetScript(scriptType, fn)
    if not self.scriptTypes[scriptType] then
        error(self.frameType .. ":SetScript(): " .. tostring(scriptType) .. " is not supported", 2)
    end
    if fn ~= nil and type(fn) ~= "function" then error("SetScript: handler must be a function", 2) end
    self.scripts[scriptType] = fn
end
function Frame:GetScript(scriptType) return self.scripts[scriptType] end
function Frame:RegisterEvent(event)
    if not W.knownEvents[event] then
        error("Frame:RegisterEvent(): Attempt to register unknown event \"" .. tostring(event) .. "\"", 2)
    end
    self.events[event] = true
end
function Frame:UnregisterEvent(event) self.events[event] = nil end
function Frame:IsEventRegistered(event) return self.events[event] == true end
function Frame:CreateTexture(name, layer)
    if name ~= nil then error("stubs: regions must not be named (it would create a global)", 2) end
    local texture = setmetatable({ objectType = "Texture", parent = self, layer = layer,
        points = {}, shown = true }, Texture)
    W.regions[#W.regions + 1] = texture
    return texture
end
function Frame:CreateFontString(name, layer)
    if name ~= nil then error("stubs: regions must not be named (it would create a global)", 2) end
    local fontString = setmetatable({ objectType = "FontString", parent = self, layer = layer,
        points = {}, shown = true, text = "", wordWrap = true }, FontString)
    W.regions[#W.regions + 1] = fontString
    return fontString
end
function Frame:EnableMouse(enabled)
    if type(enabled) ~= "boolean" then error("EnableMouse needs a boolean", 2) end
    self.mouseEnabled = enabled
end
function Frame:IsMouseEnabled() return self.mouseEnabled == true end
function Frame:SetMovable(movable) self.movable = movable == true end
function Frame:SetClampedToScreen(clamped) self.clamped = clamped == true end
function Frame:RegisterForDrag(...) self.dragButtons = { ... } end
function Frame:StartMoving()
    if not self.movable then error("StartMoving: frame is not movable", 2) end
    self.moving = true
end
function Frame:StopMovingOrSizing() self.moving = false end
function Frame:SetFrameStrata(strata) self.strata = strata end
function Frame:SetFrameLevel(level) self.level = number(level, "SetFrameLevel") end
function Frame:SetHitRectInsets(l, r, t, b)
    self.hitRect = { number(l, "l"), number(r, "r"), number(t, "t"), number(b, "b") }
end

-- StatusBar
local StatusBar = class(Frame)
function StatusBar:SetStatusBarTexture(texture) self.barTexture = texture end
function StatusBar:SetMinMaxValues(low, high)
    if not (W.isSecret(low) or W.isSecret(high)) then
        number(low, "min")
        number(high, "max")
    end
    self.min, self.max = low, high
end
function StatusBar:GetMinMaxValues() return self.min, self.max end
function StatusBar:SetValue(value)
    if not W.isSecret(value) then number(value, "SetValue") end
    self.value = value
end
function StatusBar:GetValue() return self.value end
-- The client animates the bar from the duration object; the stub records what it was given.
function StatusBar:SetTimerDuration(duration, interpolation, direction)
    if not W.isDuration(duration) then error("SetTimerDuration: not a duration object", 2) end
    number(interpolation, "SetTimerDuration interpolation")
    number(direction, "SetTimerDuration direction")
    self.timer = { duration = duration, interpolation = interpolation, direction = direction }
end
function StatusBar:SetStatusBarColor(r, g, b, a)
    self.barColor = { number(r, "r"), number(g, "g"), number(b, "b"), number(a == nil and 1 or a, "a") }
end

-- CheckButton
local CheckButton = class(Frame)
CheckButton.scriptTypes = setmetatable({ OnClick = true, PreClick = true, PostClick = true },
    { __index = Frame.scriptTypes })
function CheckButton:SetChecked(checked) self.checked = checked and true or false end
function CheckButton:GetChecked() return self.checked == true end
function CheckButton:RegisterForClicks(...) self.clickButtons = { ... } end
local function buttonArt(field)
    return function(self, asset)
        if asset ~= nil and type(asset) ~= "string" and type(asset) ~= "number" then
            error(field .. ": bad texture " .. type(asset), 2)
        end
        self[field] = asset
    end
end
CheckButton.SetNormalTexture = buttonArt("normalTexture")
CheckButton.SetPushedTexture = buttonArt("pushedTexture")

-- Slider: SetValue clamps and fires OnValueChanged (also for the addon's own calls, as the
-- client does), with userInput false; W.slide() is the player's drag.
local Slider = class(Frame)
Slider.scriptTypes = setmetatable({ OnValueChanged = true, OnMinMaxChanged = true },
    { __index = Frame.scriptTypes })
function Slider:SetOrientation(o)
    if o ~= "HORIZONTAL" and o ~= "VERTICAL" then error("SetOrientation: bad orientation", 2) end
    self.orientation = o
end
function Slider:SetThumbTexture(asset)
    if type(asset) ~= "string" and type(asset) ~= "number" then error("SetThumbTexture: asset", 2) end
    if not self.thumb then self.thumb = Frame.CreateTexture(self, nil, "OVERLAY") end
    self.thumb.texture = asset
end
function Slider:GetThumbTexture() return self.thumb end
function Slider:SetMinMaxValues(low, high)
    self.min, self.max = number(low, "min"), number(high, "max")
    if self.value then Slider.SetValue(self, self.value) end
end
function Slider:GetMinMaxValues() return self.min, self.max end
function Slider:SetValueStep(step) self.step = number(step, "SetValueStep") end
function Slider:SetObeyStepOnDrag(obey) self.obeyStep = obey == true end
local function setSliderValue(self, value, userInput)
    value = number(value, "SetValue")
    if self.min and value < self.min then value = self.min end
    if self.max and value > self.max then value = self.max end
    local changed = value ~= self.value
    self.value = value
    local handler = self.scripts.OnValueChanged
    if changed and handler then handler(self, value, userInput) end
end
function Slider:SetValue(value) setSliderValue(self, value, false) end
function Slider:GetValue() return self.value end
function W.slide(slider, value, release)
    if not W.isVisible(slider) then error("stubs: dragging a slider that is not visible", 2) end
    setSliderValue(slider, value, true)
    if release ~= false then W.mouseUp(slider) end
end

-- Cooldown (CooldownFrameTemplate): the client's swipe and countdown numbers. It takes a
-- duration object (secret times included) or plain start and length.
local Cooldown = class(Frame)
function Cooldown:SetCooldownFromDurationObject(duration, clearIfZero)
    if not W.isDuration(duration) then error("SetCooldownFromDurationObject: not a duration object", 2) end
    if clearIfZero ~= nil and type(clearIfZero) ~= "boolean" then error("clearIfZero: boolean", 2) end
    self.cooldown = { duration = duration }
end
function Cooldown:SetCooldown(start, length)
    self.cooldown = { start = number(start, "SetCooldown start"), length = number(length, "SetCooldown length") }
end
function Cooldown:Clear() self.cooldown = nil end
function Cooldown:SetReverse(reverse) self.reverse = reverse == true end
function Cooldown:SetDrawEdge(draw) self.drawEdge = draw == true end
function Cooldown:SetHideCountdownNumbers(hide) self.hideNumbers = hide == true end
function Cooldown:GetCountdownFontString()
    if not self.countdown then self.countdown = Frame.CreateFontString(self, nil, "OVERLAY") end
    return self.countdown
end

W.classes = {
    Region = Region, Frame = Frame, StatusBar = StatusBar, CheckButton = CheckButton, Slider = Slider,
    Cooldown = Cooldown, Texture = Texture, FontString = FontString,
}
local FRAME_TYPES = { Frame = Frame, StatusBar = StatusBar, CheckButton = CheckButton, Slider = Slider,
    Cooldown = Cooldown }
local TEMPLATES = { CooldownFrameTemplate = "Cooldown" }

function CreateFrame(frameType, name, parent, template)
    local meta = FRAME_TYPES[frameType]
    if not meta then error("CreateFrame: frame type " .. tostring(frameType) .. " is not stubbed", 2) end
    if name ~= nil then error("stubs: frames must not be named (it would create a global)", 2) end
    if template ~= nil and TEMPLATES[template] ~= frameType then
        error("stubs: templates are not available (" .. tostring(template) .. ")", 2)
    end
    if parent ~= nil and type(parent) ~= "table" then error("CreateFrame: bad parent", 2) end
    local frame = setmetatable({
        objectType = "Frame", frameType = frameType, parent = parent, points = {}, scripts = {},
        events = {}, shown = true, mouseEnabled = false, checked = false,
    }, meta)
    W.frames[#W.frames + 1] = frame
    return frame
end

UIParent = CreateFrame("Frame")
UIParent.width, UIParent.height = W.SCREEN_WIDTH, W.SCREEN_HEIGHT

-- secrets ---------------------------------------------------------------------------------

local secrets = setmetatable({}, { __mode = "k" })
local function forbidden() error("attempt to perform an operation on a secret value", 2) end
local SECRET_META = {
    __add = forbidden, __sub = forbidden, __mul = forbidden, __div = forbidden, __mod = forbidden,
    __unm = forbidden, __concat = forbidden, __lt = forbidden, __le = forbidden, __eq = forbidden,
    __index = forbidden, __newindex = forbidden, __call = forbidden, __tostring = forbidden,
    __len = forbidden,
}

-- A value that may only be handed to issecretvalue or to a widget.
function W.secret()
    local value = setmetatable({}, SECRET_META)
    secrets[value] = true
    return value
end
function W.isSecret(value) return type(value) == "table" and secrets[value] == true end

-- Duration objects (C_DurationUtil, C_Spell.GetSpellCooldownDuration). In combat their times
-- read as secrets, as in the client; widgets still accept the object itself.
local durations = setmetatable({}, { __mode = "k" })
local Duration = {}
Duration.__index = Duration
function Duration:SetTimeFromStart(start, length)
    number(start, "SetTimeFromStart start")
    number(length, "SetTimeFromStart length")
    self.start, self.length = start, length
end
function Duration:GetRemainingDuration()
    if self.secret then return W.secret() end
    return math.max(self.start + self.length - GetTime(), 0)
end
function Duration:GetTotalDuration()
    if self.secret then return W.secret() end
    return self.length
end
local function newDuration(start, length, secret)
    local d = setmetatable({ start = start or 0, length = length or 0, secret = secret == true }, Duration)
    durations[d] = true
    return d
end
-- The client's duration objects are userdata. The sandbox has no newproxy, so type() reports
-- them as userdata instead: a type(x) == "table" check in addon code fails here as in game.
local rawType = type
function type(value)
    if durations[value] then return "userdata" end
    return rawType(value)
end
function W.isDuration(value) return value ~= nil and durations[value] == true end
C_DurationUtil = {}
function C_DurationUtil.CreateDuration() return newDuration(0, 0, false) end
Enum = Enum or {}
Enum.StatusBarInterpolation = { Immediate = 0, ExponentialEaseOut = 1 }
Enum.StatusBarTimerDirection = { ElapsedTime = 0, RemainingTime = 1 }
function issecretvalue(value) return W.isSecret(value) end

-- timers, events, input -------------------------------------------------------------------

C_Timer = {}
function C_Timer.After(delay, fn)
    number(delay, "C_Timer.After delay")
    if type(fn) ~= "function" then error("C_Timer.After: callback must be a function", 2) end
    W.timerSeq = W.timerSeq + 1
    W.timers[#W.timers + 1] = { at = W.now + delay, seq = W.timerSeq, fn = fn }
end

-- Move the clock forward and run every timer that falls due, in order. Returns how many ran.
function W.advance(seconds)
    W.now = W.now + (seconds or 0)
    local ran = 0
    while ran < 10000 do
        local best = nil
        for i = 1, #W.timers do
            local timer = W.timers[i]
            if timer.at <= W.now and (not best or timer.at < W.timers[best].at
                or (timer.at == W.timers[best].at and timer.seq < W.timers[best].seq)) then
                best = i
            end
        end
        if not best then break end
        local timer = table.remove(W.timers, best)
        timer.fn()
        ran = ran + 1
    end
    return ran
end

function W.pendingTimers() return #W.timers end

-- A repeating timer: reschedules itself until cancelled.
function C_Timer.NewTicker(seconds, fn)
    number(seconds, "C_Timer.NewTicker seconds")
    if type(fn) ~= "function" then error("C_Timer.NewTicker: callback must be a function", 2) end
    local ticker = { cancelled = false }
    function ticker:Cancel() self.cancelled = true end
    function ticker:IsCancelled() return self.cancelled end
    local function tick()
        if ticker.cancelled then return end
        fn(ticker)
        if not ticker.cancelled then C_Timer.After(seconds, tick) end
    end
    C_Timer.After(seconds, tick)
    W.tickers[#W.tickers + 1] = ticker
    return ticker
end

function W.liveTickers()
    local n = 0
    for i = 1, #W.tickers do if not W.tickers[i].cancelled then n = n + 1 end end
    return n
end

function W.fire(event, ...)
    local targets = {}
    for i = 1, #W.frames do
        if W.frames[i].events[event] then targets[#targets + 1] = W.frames[i] end
    end
    for i = 1, #targets do
        local handler = targets[i].scripts.OnEvent
        if handler then handler(targets[i], event, ...) end
    end
    return #targets
end

function W.update(elapsed)
    local targets = {}
    for i = 1, #W.frames do
        if W.frames[i].scripts.OnUpdate then targets[#targets + 1] = W.frames[i] end
    end
    for i = 1, #targets do
        local handler = targets[i].scripts.OnUpdate
        if handler then handler(targets[i], elapsed or 0.016) end
    end
end

function W.isVisible(region)
    local current = region
    local guard = 0
    while current and guard < 100 do
        if not current.shown then return false end
        if current == UIParent then return true end
        current = current.parent
        guard = guard + 1
    end
    return false
end

-- A left click on a (check) button, the way the client delivers it.
function W.click(button)
    if not W.isVisible(button) then error("stubs: clicking a button that is not visible", 2) end
    if button.frameType == "CheckButton" then button.checked = not button.checked end
    local handler = button.scripts.OnClick
    if handler then handler(button, "LeftButton", false) end
end

function W.mouseUp(frame, mouseButton)
    if not frame.mouseEnabled then return false end
    local handler = frame.scripts.OnMouseUp
    if handler then handler(frame, mouseButton or "LeftButton") end
    return handler ~= nil
end

-- Drag a frame so its top left corner ends at (left, top). Returns true when it moved.
function W.drag(frame, left, top)
    if not frame.mouseEnabled then return false end
    local start = frame.scripts.OnDragStart
    if start then start(frame, "LeftButton") end
    local moved = frame.moving == true
    if moved then frame.dragLeft, frame.dragTop = left, top end
    local stop = frame.scripts.OnDragStop
    if stop then stop(frame) end
    return moved
end

function W.scriptCount(frame)
    local n = 0
    for _ in pairs(frame.scripts) do n = n + 1 end
    return n
end

function W.count(frameType)
    local n = 0
    for i = 1, #W.frames do
        if W.frames[i].frameType == frameType then n = n + 1 end
    end
    return n
end

-- game state ------------------------------------------------------------------------------

STANDARD_TEXT_FONT = "Fonts\\FRIZQT__.TTF"
GameFontNormal = {}
NUM_BAG_SLOTS = 4
SlashCmdList = {}
DEFAULT_CHAT_FRAME = {}
function DEFAULT_CHAT_FRAME:AddMessage(message)
    W.printed[#W.printed + 1] = tostring(message)
end
function print(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
    W.printed[#W.printed + 1] = table.concat(parts, " ")
end
function geterrorhandler()
    return function(message) W.errors[#W.errors + 1] = tostring(message) end
end
function IsLoggedIn() return W.loggedIn end

function GetMoney() return W.game.money end

C_Container = {}
function C_Container.GetContainerNumSlots(bag)
    local entry = W.game.bags[bag]
    if entry == nil then return 0 end
    return entry.slots
end
function C_Container.GetContainerNumFreeSlots(bag)
    local entry = W.game.bags[bag]
    if entry == nil then return 0, 0 end
    return entry.free, 0
end
-- Slot contents: bag 0 holds the carried items (count above 0) in item id order.
function C_Container.GetContainerItemInfo(bag, slot)
    if bag ~= 0 then return nil end
    local ids = {}
    for id, item in pairs(W.game.items) do
        if (item.count or 0) > 0 then ids[#ids + 1] = id end
    end
    table.sort(ids)
    local id = ids[slot]
    if not id then return nil end
    local item = W.game.items[id]
    return { itemID = id, stackCount = item.count, iconFileID = item.icon,
        hyperlink = "|cffffffff|Hitem:" .. id .. "::::::::|h[" .. item.name .. "]|h|r" }
end
function C_Container.GetBagName(bag)
    local entry = W.game.bags[bag]
    if entry == nil or bag == 0 then return nil end   -- the backpack has no item name
    return entry.name
end

C_Item = {}
function C_Item.GetItemCount(itemId)
    number(itemId, "GetItemCount itemId")
    local item = W.game.items[itemId]
    if item == nil then return 0 end
    return item.count
end
-- By name only for items the client has cached, as in game.
function C_Item.GetItemInfoInstant(info)
    if type(info) == "number" then return W.game.items[info] and info or nil end
    for id, item in pairs(W.game.items) do
        if item.cached ~= false and type(info) == "string" and string.lower(item.name) == string.lower(info) then
            return id, "Trade Goods", "Metal & Stone", "", item.icon, 7, 7
        end
    end
    return nil
end
function C_Item.GetItemInfo(itemId)
    local item = W.game.items[itemId]
    if item == nil or item.cached == false then return nil end
    return item.name, "[link]", 1, 1, 1, "Trade Goods", "Metal & Stone", 20, "", item.icon, 100
end
function C_Item.GetItemIconByID(itemId)
    local item = W.game.items[itemId]
    return item and item.icon or nil
end

-- Character, professions, reputation, quests and durability. Shapes and values follow what
-- the Forever client returned to /framecraft probe (Dec 2026), including the holes in
-- GetProfessions and the plain tables of the C_ APIs.
local function read(value) if type(value) == "function" then return value() end return value end

function UnitName(unit) if unit == "player" then return read(W.game.player.name), nil end end
function UnitLevel(unit) if unit == "player" then return read(W.game.player.level) end end
function UnitClass(unit) if unit == "player" then return W.game.player.class, "PALADIN", 2 end end
function UnitRace(unit) if unit == "player" then return W.game.player.race, "Dwarf", 3 end end
function UnitXP(unit) if unit == "player" then return read(W.game.player.xp) end end
function UnitXPMax(unit) if unit == "player" then return read(W.game.player.xpMax) end end
function GetXPExhaustion() return W.game.player.rested end
function GetGuildInfo(unit) if unit == "player" then return W.game.player.guild end end

function GetProfessions()
    local slots = W.game.professionSlots
    return slots[1], slots[2], slots[3], slots[4], slots[5], slots[6], slots[7]
end
function GetProfessionInfo(index)
    local p = W.game.professions[index]
    if not p then error("GetProfessionInfo: bad index") end
    return p.name, p.icon, read(p.level), p.max, 1, index + 86, 129, p.bonus or 0, -1, 0, p.name
end

C_SkillInfo = {}
function C_SkillInfo.GetNumSkillLines() return #W.game.skills end
function C_SkillInfo.GetSkillLineInfo(index)
    local s = W.game.skills[index]
    if not s then return nil end
    return { skillID = s.id or 0, name = read(s.name), isHeader = s.header == true, isCollapsed = false,
        rank = s.rank or 0, tempPoints = 0, modifier = s.bonus or 0, maxRank = s.max or 0,
        isAbandonable = false, description = "" }
end
function UnitDefenseSkill(unit)
    if unit == "player" then return W.game.defense[1], W.game.defense[2] end
end

C_Reputation = {}
function C_Reputation.GetNumFactions() return #W.game.factions end
function C_Reputation.GetFactionDataByIndex(index)
    local f = W.game.factions[index]
    if not f then return nil end
    local copy = {}
    for k, v in pairs(f) do copy[k] = v end
    return copy
end

C_QuestLog = {}
function C_QuestLog.GetNumQuestLogEntries()
    local quests = 0
    for i = 1, #W.game.questLog do if not W.game.questLog[i].isHeader then quests = quests + 1 end end
    return #W.game.questLog, quests
end
function C_QuestLog.GetInfo(index)
    local q = W.game.questLog[index]
    if not q then return nil end
    return { title = q.title, level = q.level or 0, questID = q.questID or 0, isHeader = q.isHeader == true,
        isHidden = false, isCollapsed = false, questLogIndex = index }
end
function C_QuestLog.IsComplete(questID)
    for i = 1, #W.game.questLog do
        if W.game.questLog[i].questID == questID then return W.game.questLog[i].complete == true end
    end
    return false
end
function C_QuestLog.GetQuestObjectives(questID)
    for i = 1, #W.game.questLog do
        local q = W.game.questLog[i]
        if q.questID == questID then
            local out = {}
            for j = 1, #(q.objectives or {}) do
                local o = q.objectives[j]
                out[j] = { text = o.text, type = "monster", finished = o.finished == nil and o.have >= o.need or o.finished == true,
                    numFulfilled = o.have, numRequired = o.need }
            end
            return out
        end
    end
    return {}
end

function GetInventoryItemDurability(slot)
    local d = W.game.durability[slot]
    if not d then return nil end
    return read(d[1]), d[2]
end

-- Equipment, currencies, auras, cooldowns, group, lockouts, location and time.
function GetInventoryItemID(unit, slot)
    if unit ~= "player" then return nil end
    local e = W.game.equipment[slot]
    return e and e.id or nil
end
function GetInventoryItemTexture(unit, slot)
    local e = unit == "player" and W.game.equipment[slot]
    return e and e.icon or nil
end
function GetAverageItemLevel() return W.game.averageItemLevel, W.game.averageItemLevel end

C_CurrencyInfo = {}
function C_CurrencyInfo.GetCurrencyListSize() return #W.game.currencies end
function C_CurrencyInfo.GetCurrencyListInfo(index)
    local c = W.game.currencies[index]
    if not c then return nil end
    return { name = c.name, isHeader = c.header == true, currencyID = c.id or 0, quantity = c.count or 0,
        maxQuantity = c.max or 0, iconFileID = c.icon, discovered = true }
end

function GetTime() return W.now + 1000 end
function InCombatLockdown() return W.combat == true end
function UnitGUID(unit)
    if type(unit) ~= "string" then error("UnitGUID: unit", 2) end
    return unit .. "-" .. tostring(W.generation or 0)
end

-- The client renders the unit's portrait into the texture; the stub records which unit.
function SetPortraitTexture(texture, unit, disableMasking)
    if type(texture) ~= "table" or texture.objectType ~= "Texture" then
        error("SetPortraitTexture: not a texture", 2)
    end
    if type(unit) ~= "string" then error("SetPortraitTexture: unit must be a string", 2) end
    texture.portrait = unit
    texture.portraitCount = (texture.portraitCount or 0) + 1
    texture.texture = nil
end

-- In combat an aura's times are secret (W.combat); its instance id stays plain.
C_UnitAuras = {}
local function auraData(unit, a, filter)
    local secret = W.combat and (a.duration or 0) > 0
    return { name = read(a.name), icon = a.icon, applications = a.stacks or 0, spellId = a.id or 0,
        auraInstanceID = a.instance or a.id,
        duration = secret and W.secret() or (a.duration or 0),
        expirationTime = secret and W.secret() or (a.expires and (a.expires + 1000) or 0),
        isHelpful = filter == "HELPFUL" }
end
local function auraByInstance(unit, instance)
    local lists = W.game.auras[unit]
    if not lists then return nil end
    for filter, list in pairs(lists) do
        for _, a in ipairs(list) do
            if (a.instance or a.id) == instance then return a, filter end
        end
    end
end
-- An aura with combatHidden = true reads as nil in combat (FatCooldowns TRICKS.md section 2),
-- by index and by instance; the list keeps its other entries at their indices.
local function hiddenNow(a) return W.combat and a.combatHidden end
function C_UnitAuras.GetAuraDataByIndex(unit, index, filter)
    local list = W.game.auras[unit] and W.game.auras[unit][filter]
    local a = list and list[index]
    if not a or hiddenNow(a) then return nil end
    return auraData(unit, a, filter)
end
function C_UnitAuras.GetAuraDataByAuraInstanceID(unit, instance)
    number(instance, "GetAuraDataByAuraInstanceID auraInstanceID")
    local a, filter = auraByInstance(unit, instance)
    if not a or hiddenNow(a) then return nil end
    return auraData(unit, a, filter)
end
function C_UnitAuras.GetAuraDuration(unit, instance)
    number(instance, "GetAuraDuration auraInstanceID")
    local a = auraByInstance(unit, instance)
    if not a or hiddenNow(a) then return nil end
    if not a.duration or a.duration <= 0 then return newDuration(0, 0, W.combat) end
    return newDuration(a.expires + 1000 - a.duration, a.duration, W.combat)
end

C_Spell = {}
-- Spells by name or by id, as the client takes either.
local function spellOf(spell)
    local s = W.game.spells[spell]
    if s then return s, spell end
    for name, entry in pairs(W.game.spells) do
        if entry.id == spell then return entry, name end
    end
    return nil
end
function C_Spell.GetSpellInfo(spell)
    local s, name = spellOf(spell)
    if not s then return nil end
    return { name = name, spellID = s.id, iconID = s.icon }
end
-- start is relative to the stub clock (W.now). In combat (W.combat) the times are secret but
-- the isActive and isOnGCD flags stay plain, as on the Forever client.
local GCD = 1.5
local function cooldownTimes(s)
    local start = s.start and read(s.start) or 0
    local duration = s.duration or 0
    local running = duration > 0 and start + duration > W.now
    return start, duration, running
end
function C_Spell.GetSpellCooldown(spell)
    local s = spellOf(spell)
    if not s then return nil end
    local start, duration, running = cooldownTimes(s)
    local onGCD = running and duration <= GCD
    local info = { startTime = running and (start + 1000) or 0, duration = running and duration or 0,
        isEnabled = true, modRate = 1, isActive = running, isOnGCD = onGCD }
    if W.combat then info.startTime, info.duration = W.secret(), W.secret() end
    if s.flagsHidden then info.isActive, info.isOnGCD = W.secret(), W.secret() end
    return info
end
function C_Spell.GetSpellCooldownDuration(spell)
    local s = spellOf(spell)
    if not s then return nil end
    local start, duration, running = cooldownTimes(s)
    if not running then return newDuration(0, 0, W.combat) end
    return newDuration(start + 1000, duration, W.combat)
end

function IsInRaid() return W.game.group.raid == true end
function IsInGroup() return W.game.group.raid == true or #W.game.group.party > 0 end
function GetNumGroupMembers() return #W.game.group.party + 1 end
local function member(unit)
    if unit == "player" or unit == "raid1" then return W.game.player end
    if unit == "pet" then return W.game.pet end
    local r = tonumber(string.match(unit, "^raid(%d+)$") or "")
    if r then return W.game.group.party[r - 1] end
    local i = tonumber(string.match(unit, "^party(%d)$") or "")
    return i and W.game.group.party[i] or nil
end
do
    local playerName, playerLevel, playerClass = UnitName, UnitLevel, UnitClass
    local function party(unit)
        if unit == "pet" then return W.game.pet end
        if unit == "raid1" then return W.game.player end
        local r = tonumber(string.match(unit, "^raid(%d+)$") or "")
        if r then return W.game.group.party[r - 1] end
        local i = tonumber(string.match(unit, "^party(%d)$") or "")
        return i and W.game.group.party[i] or nil
    end
    function UnitName(unit) local m = party(unit) if m then return m.name, nil end return playerName(unit) end
    function UnitLevel(unit) local m = party(unit) if m then return m.level end return playerLevel(unit) end
    function UnitClass(unit) local m = party(unit) if m then return m.class, "X", 1 end return playerClass(unit) end
end
function UnitHealth(unit) local m = member(unit) return m and read(m.health or 100) end
function UnitHealthMax(unit) local m = member(unit) return m and (m.healthMax or 100) end
function UnitIsConnected(unit) local m = member(unit) return m and m.offline ~= true end
function UnitIsDeadOrGhost(unit) local m = member(unit) return m and m.dead == true end
function UnitGroupRolesAssigned(unit) local m = member(unit) return m and m.role or "NONE" end

function RequestRaidInfo() W.game.raidInfoRequests = (W.game.raidInfoRequests or 0) + 1 end
function GetNumSavedInstances() return #W.game.lockouts end
function GetSavedInstanceInfo(index)
    local l = W.game.lockouts[index]
    if not l then return nil end
    return l.name, 1234, l.reset, 3, true, false, 0, l.raid == true, l.players, l.difficulty,
        l.total, l.killed
end

function GetRealZoneText() return W.game.location.zone end
function GetSubZoneText() return W.game.location.subZone end
function IsResting() return W.game.location.resting == true end
C_Map = {}
function C_Map.GetBestMapForUnit(unit) if unit == "player" then return W.game.location.mapId end end
function C_Map.GetPlayerMapPosition(mapId, unit)
    local loc = W.game.location
    if unit ~= "player" or mapId ~= loc.mapId or not loc.x then return nil end
    return { GetXY = function() return loc.x, loc.y end }
end
function GetGameTime() return 21, 7 end
C_DateAndTime = {}
function C_DateAndTime.GetSecondsUntilDailyReset() return 34083 end
function C_DateAndTime.GetSecondsUntilWeeklyReset() return 379683 end

-- Stats, pvp, friends, pet and mail.
function UnitStat(unit, index)
    local v = read(W.game.stats[index])
    return v, v, 0, 0
end
function UnitArmor() return 1800, 1934 end
function UnitAttackPower() return 210, 35, -5 end
function GetCritChance() return 5.12345 end
function GetSpellCritChance() return 3.5 end
function GetDodgeChance() return 4.25 end
function UnitPower(unit) local m = member(unit) return m and read(m.power or 100) end
function UnitPowerMax(unit) local m = member(unit) return m and read(m.powerMax or 100) end
function UnitExists(unit) return member(unit) ~= nil end
function GetPVPLifetimeStats() return 31, 0 end
function GetPVPSessionStats() return 2, 40 end
function C_CurrencyInfo.GetCurrencyInfo(id)
    if id == 1792 then return { name = "Honor Points", quantity = 1420, maxQuantity = 25000 } end
end
C_GuildInfo = {}
function C_GuildInfo.GuildRoster() W.game.rosterRequests = (W.game.rosterRequests or 0) + 1 end
function GetNumGuildMembers() return #W.game.guild, 1 end
function GetGuildRosterInfo(index)
    local m = W.game.guild[index]
    if not m then return nil end
    return m.name, m.rank, 1, m.level, m.class, m.zone, "", "", m.online == true
end
C_FriendList = {}
function C_FriendList.GetNumFriends() return #W.game.friends end
function C_FriendList.GetFriendInfoByIndex(index)
    local f = W.game.friends[index]
    if not f then return nil end
    return { name = f.name, level = f.level, className = f.class, area = f.zone, connected = f.online }
end
function GetPetExperience() local p = W.game.pet if p then return p.xp, p.xpMax end return 0, 0 end
function HasNewMail() return W.game.mail.new end
function GetLatestThreeSenders() return (table.unpack or unpack)(W.game.mail.senders) end

-- Back to a quiet, logged-out client with default game values. Frames stay (the client
-- cannot destroy them either), but nothing is pending and nothing has been printed.
function W.reset()
    W.generation = (W.generation or 0) + 1   -- a fresh world: units get new GUIDs
    W.now, W.timers, W.timerSeq = 0, {}, 0
    W.tickers = {}
    W.printed, W.errors = {}, {}
    W.missingFonts = {}
    W.loggedIn = false
    W.combat = false
    W.game = {
        money = 1234567,
        bags = { [0] = { slots = 16, free = 10 }, [1] = { slots = 14, free = 0, name = "Linen Bag" } },
        items = {
            [3858] = { count = 12, name = "Mithril Ore", icon = 134579 },
            [7912] = { count = 0, name = "Solid Stone", icon = 135240, cached = false },
            [8545] = { count = 7, name = "Heavy Mageweave Bandage", icon = 133690 },
        },
        player = { name = "Stubadin", level = 45, class = "Paladin", race = "Dwarf", xp = 40886,
            xpMax = 117500, rested = 4890, guild = nil, health = 3420, healthMax = 4211,
            power = 1742, powerMax = 1742 },
        professionSlots = { 6, 8, 5, nil, 7 },
        defense = { 225, 4 },
        skills = {
            { name = "Class Skills", header = true },
            { id = 594, name = "Holy", rank = 1, max = 1 },
            { name = "Weapon Skills", header = true },
            { id = 160, name = "Maces", rank = 212, bonus = 5, max = 225 },
            { id = 172, name = "Two-Handed Swords", rank = 178, max = 225 },
            { id = 95, name = "Defense", rank = 225, bonus = 4, max = 225 },
            { name = "Languages", header = true },
            { id = 98, name = "Language: Common", rank = 300, max = 300 },
        },
        professions = {
            [5] = { name = "First Aid", icon = 135966, level = 270, max = 300 },
            [6] = { name = "Blacksmithing", icon = 136241, level = 198, max = 225 },
            [7] = { name = "Cooking", icon = 133971, level = 6, max = 75 },
            [8] = { name = "Mining", icon = 136248, level = 227, bonus = 4, max = 300 },
        },
        factions = {
            { name = "Alliance", factionID = 469, isHeader = true, isHeaderWithRep = false, reaction = 5,
                currentStanding = 7715, currentReactionThreshold = 3000, nextReactionThreshold = 9000 },
            { name = "Darnassus", factionID = 69, isHeader = false, reaction = 6, isWatched = false,
                currentStanding = 12378, currentReactionThreshold = 9000, nextReactionThreshold = 21000,
                atWarWith = false },
            { name = "Stormwind", factionID = 72, isHeader = false, reaction = 6, isWatched = true,
                currentStanding = 18827, currentReactionThreshold = 9000, nextReactionThreshold = 21000,
                atWarWith = false },
            { name = "Other", factionID = 0, isHeader = true, isHeaderWithRep = false, reaction = 2,
                currentStanding = 0, currentReactionThreshold = 0, nextReactionThreshold = 0 },
            { name = "Timbermaw Hold", factionID = 576, isHeader = false, reaction = 8,
                currentStanding = 42999, currentReactionThreshold = 42000, nextReactionThreshold = 42000,
                atWarWith = false },
        },
        questLog = {
            { title = "Desolace", isHeader = true },
            { title = "Down the Scarlet Path", level = 39, questID = 261,
                objectives = { { text = "Scarlet Crusaders slain: 4/10", have = 4, need = 10 } } },
            { title = "Feralas", isHeader = true },
            { title = "The High Wilderness", level = 44, questID = 2982, complete = true, objectives = {} },
        },
        durability = { [1] = { 70, 70 }, [5] = { 90, 115 }, [10] = { 28, 45 }, [16] = { 75, 75 } },
        averageItemLevel = 41.6,
        equipment = { [1] = { id = 10000, icon = 133071 }, [4] = { id = 10001, icon = 135022 },
            [16] = { id = 10002, icon = 133476 } },
        currencies = {
            { name = "Player vs. Player", header = true },
            { id = 1792, name = "Honor Points", count = 1420, max = 25000, icon = 2173919 },
            { name = "Professions & Tradeskills", header = true },
            { id = 3402, name = "Merchant's Favor", count = 7, icon = 135725 },
        },
        auras = {
            player = {
                HELPFUL = {
                    { name = "Blessing of Might", id = 19838, icon = 135906, duration = 300, expires = 125 },
                    { name = "Devotion Aura", id = 465, icon = 135893 },
                },
                HARMFUL = { { name = "Weakened Soul", id = 6788, icon = 135871, duration = 15, expires = 9.4,
                    stacks = 2 } },
            },
        },
        spells = {
            ["Hammer of Justice"] = { id = 853, icon = 135963, start = 0, duration = 60 },
            ["Lay on Hands"] = { id = 633, icon = 135928, start = -100, duration = 3600 },
            ["Holy Light"] = { id = 635, icon = 135920, start = 0, duration = 1.5 },
        },
        group = { raid = false, party = {
            { name = "Ja-Ki", class = "Rogue", level = 39, health = 80, healthMax = 100, role = "DAMAGER" },
            { name = "Bamse-Maxer", class = "Warrior", level = 36, dead = true, role = "TANK" },
        } },
        lockouts = { { name = "Scarlet Monastery", difficulty = "Normal", players = 5, reset = 50000,
            total = 4, killed = 2 } },
        location = { zone = "Stormwind City", subZone = "Trade District", mapId = 1453, x = 0.6123,
            y = 0.7456, resting = true },
        stats = { 120, 60, 140, 70, 80 },
        guild = {
            { name = "Zed", rank = "Member", level = 40, class = "Mage", zone = "Tanaris", online = false },
            { name = "Amy", rank = "Officer", level = 45, class = "Priest", zone = "Ironforge", online = true },
        },
        friends = { { name = "Ja-Ki", level = 39, class = "Rogue", zone = "Feralas", online = true } },
        pet = nil,
        mail = { new = true, senders = { "Ja-Ki", "Auction House" } },
    }
    W.game.items[10000] = { name = "Crested Heater Shield", icon = 133071, count = 1 }
    W.game.items[10001] = { name = "White Linen Shirt", icon = 135022, count = 1 }
end
W.reset()
