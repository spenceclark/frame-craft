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
function Texture:SetTexCoord(l, r, t, b)
    self.texCoord = { number(l, "l"), number(r, "r"), number(t, "t"), number(b, "b") }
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

W.classes = {
    Region = Region, Frame = Frame, StatusBar = StatusBar, CheckButton = CheckButton,
    Texture = Texture, FontString = FontString,
}
local FRAME_TYPES = { Frame = Frame, StatusBar = StatusBar, CheckButton = CheckButton }

function CreateFrame(frameType, name, parent, template)
    local meta = FRAME_TYPES[frameType]
    if not meta then error("CreateFrame: frame type " .. tostring(frameType) .. " is not stubbed", 2) end
    if name ~= nil then error("stubs: frames must not be named (it would create a global)", 2) end
    if template ~= nil then error("stubs: templates are not available (" .. tostring(template) .. ")", 2) end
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

C_Item = {}
function C_Item.GetItemCount(itemId)
    number(itemId, "GetItemCount itemId")
    local item = W.game.items[itemId]
    if item == nil then return 0 end
    return item.count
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

-- Back to a quiet, logged-out client with default game values. Frames stay (the client
-- cannot destroy them either), but nothing is pending and nothing has been printed.
function W.reset()
    W.now, W.timers, W.timerSeq = 0, {}, 0
    W.printed, W.errors = {}, {}
    W.missingFonts = {}
    W.loggedIn = false
    W.game = {
        money = 1234567,
        bags = { [0] = { slots = 16, free = 10 }, [1] = { slots = 14, free = 0 } },
        items = {
            [3858] = { count = 12, name = "Mithril Ore", icon = 134579 },
            [7912] = { count = 0, name = "Solid Stone", icon = 135240, cached = false },
        },
    }
end
W.reset()
