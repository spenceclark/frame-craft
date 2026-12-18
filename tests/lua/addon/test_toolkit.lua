-- groups:
-- load: tests/lua/addon/wow_stubs.lua, addon/FrameCraft/files.txt
-- The native toolkit (docs/contracts.md section 5.1) against the WoW stubs.
local _, ns, T = ...
local W = WowStubs
local Addon = ns.FrameCraft.Addon
local Toolkit = Addon.NativeToolkit
local TITLE = Toolkit.THEME.titleHeight

local function newToolkit(prefs)
    W.reset()
    local errors = {}
    local toolkit = Toolkit.new({
        prefs = prefs and function(id) return prefs[id] end or nil,
        onError = function(where, err) errors[#errors + 1] = where .. ": " .. tostring(err) end,
    })
    return toolkit, errors
end

local function anchor(region, index)
    return region.points[index or 1]
end

T.test("createRoot makes a visible, movable, clamped window anchored by its top left", function()
    local toolkit = newToolkit()
    local root = toolkit:createRoot("panel-1")
    local frame = root.frame
    T.ok(W.isVisible(frame))
    T.eq(frame.movable, true)
    T.eq(frame.clamped, true)
    T.eq(frame.mouseEnabled, true, "unlocked windows take the mouse so they can be dragged")
    T.eq(#frame.points, 1)
    T.eq(anchor(frame).point, "TOPLEFT")
    T.ok(anchor(frame).relativeTo == UIParent)
    T.ok(anchor(root.content).relativeTo == frame)
    T.eq({ anchor(root.content).x, anchor(root.content).y }, { 0, -TITLE })
    T.ok(toolkit:getRoot("panel-1") == root)
end)

T.test("setRootProps shows the title as data and setRootSize adds the title bar", function()
    local toolkit = newToolkit()
    local root = toolkit:createRoot("panel-1")
    toolkit:setRootProps(root, { title = "Bags |cffff0000red|r" })
    T.eq(root.titleText.text, "Bags ||cffff0000red||r")
    toolkit:setRootSize(root, 320, 180)
    T.eq({ root.content.width, root.content.height }, { 320, 180 })
    T.eq({ root.frame.width, root.frame.height }, { 320, 180 + TITLE })
    -- growing keeps the top left anchor, so the window grows downward
    toolkit:setRootSize(root, 320, 400)
    T.eq(anchor(root.frame).point, "TOPLEFT")
    T.eq(root.frame.height, 400 + TITLE)
    toolkit:setRootSize(root, "wide", nil)                 -- nonsense is ignored
    T.eq({ root.frame.width, root.frame.height }, { 320, 400 + TITLE })
end)

T.test("text widget: font before text, colour, alignment, wrapping, rect", function()
    local toolkit = newToolkit()
    local root = toolkit:createRoot("p")
    local widget = toolkit:create(root, "text", "root/children:1#text")
    T.eq(widget.kind, "text")
    T.eq(widget.key, "root/children:1#text")
    toolkit:setProps(widget, {
        text = "Hello", size = 16, color = { r = 1, g = 0.5, b = 0.25, a = 1 }, align = "right", wrap = true,
    })
    local fs = widget.fontString
    T.eq(fs.text, "Hello")
    T.eq(fs.fontSize, 16)
    T.eq(fs.font, STANDARD_TEXT_FONT)
    T.eq(fs.textColor, { 1, 0.5, 0.25, 1 })
    T.eq(fs.justifyH, "RIGHT")
    T.eq(fs.wordWrap, true)
    toolkit:setRect(widget, 10, 24, 200, 18)
    local frame = widget.frame
    T.ok(frame.parent == root.content)
    T.eq(#frame.points, 1)
    T.eq(anchor(frame).point, "TOPLEFT")
    T.ok(anchor(frame).relativeTo == root.content)
    T.eq({ anchor(frame).x, anchor(frame).y }, { 10, -24 }, "content y grows downward")
    T.eq({ frame.width, frame.height }, { 200, 18 })
    T.ok(W.isVisible(frame))
    -- defaults: nil colour is the theme colour, nil align is left, wrap off, positional colours work
    toolkit:setProps(widget, { text = "x", color = { 0, 1, 0 } })
    T.eq(fs.textColor, { 0, 1, 0, 1 })
    T.eq(fs.justifyH, "LEFT")
    T.eq(fs.wordWrap, false)
    T.eq(fs.fontSize, Toolkit.THEME.textSize)
    toolkit:setProps(widget, { text = "y" })
    T.eq(fs.textColor, Toolkit.THEME.text)
    -- moving again replaces the anchor instead of adding one
    toolkit:setRect(widget, 0, 0, 50, 10)
    T.eq(#frame.points, 1)
    -- a box without area is hidden (a zero-width font string would be unbounded), then shown again
    toolkit:setRect(widget, 0, 0, 0, 10)
    T.eq(frame.shown, false)
    toolkit:setRect(widget, 0, 0, 50, 10)
    T.eq(frame.shown, true)
    toolkit:setRect(widget, "a", nil, 50, 10)              -- nonsense is ignored
    T.eq({ frame.width, frame.height }, { 50, 10 })
end)

T.test("text from a panel is data: pipes are escaped, numbers are not printed as 3.0", function()
    local toolkit = newToolkit()
    local root = toolkit:createRoot("p")
    local widget = toolkit:create(root, "text", "k")
    toolkit:setProps(widget, { text = "|TInterface\\Icons\\x:16|t |Hlink|h" })
    T.eq(widget.fontString.text, "||TInterface\\Icons\\x:16||t ||Hlink||h")
    toolkit:setProps(widget, { text = 3 })
    T.eq(widget.fontString.text, "3")
    toolkit:setProps(widget, { text = "a\0b\tc\nd" })
    T.eq(widget.fontString.text, "a b c\nd")
    toolkit:setProps(widget, {})
    T.eq(widget.fontString.text, "")
end)

T.test("bar widget: value, max, colour, overlay text, unknown stays empty", function()
    local toolkit = newToolkit()
    local root = toolkit:createRoot("p")
    local widget = toolkit:create(root, "bar", "k#bar")
    T.eq(widget.frame.frameType, "StatusBar")
    toolkit:setProps(widget, { value = 12, max = 50, color = { r = 0.2, g = 0.8, b = 0.3, a = 1 }, text = "12 / 50" })
    T.eq({ widget.frame.min, widget.frame.max, widget.frame.value }, { 0, 50, 12 })
    T.eq(widget.frame.barColor, { 0.2, 0.8, 0.3, 1 })
    T.eq(widget.fontString.text, "12 / 50")
    toolkit:setProps(widget, { value = 99, max = 50 })
    T.eq(widget.frame.value, 50, "clamped to max")
    T.eq(widget.frame.barColor, Toolkit.THEME.bar)
    T.eq(widget.fontString.text, "")
    toolkit:setProps(widget, { value = nil, max = nil })
    T.eq({ widget.frame.min, widget.frame.max, widget.frame.value }, { 0, 1, 0 })
    toolkit:setProps(widget, { value = W.secret(), max = W.secret() })   -- never compared
    T.eq({ widget.frame.min, widget.frame.max, widget.frame.value }, { 0, 1, 0 })
    toolkit:setProps(widget, { value = -5, max = 0 })
    T.eq({ widget.frame.max, widget.frame.value }, { 1, 0 })
end)

T.test("check widget: label, checked, toggle event with the new state", function()
    local toolkit = newToolkit()
    local root = toolkit:createRoot("p")
    local widget = toolkit:create(root, "check", "k#item:Check mail")
    T.eq(widget.button.frameType, "CheckButton")
    toolkit:setProps(widget, { label = "Check mail", checked = false })
    toolkit:setRect(widget, 10, 40, 300, 18)
    T.eq(widget.fontString.text, "Check mail")
    T.eq(widget.button.checked, false)
    T.eq(widget.mark.shown, false)
    T.eq(widget.button.hitRect[2], -(300 - Toolkit.THEME.checkBox), "the whole row is clickable")
    local seen = {}
    toolkit:on(widget, "toggle", function(checked) seen[#seen + 1] = checked end)
    W.click(widget.button)
    T.eq(seen, { true })
    T.eq(widget.mark.shown, true)
    W.click(widget.button)
    T.eq(seen, { true, false })
    T.eq(widget.mark.shown, false)
    toolkit:setProps(widget, { label = "Check mail", checked = true })
    T.eq(widget.button.checked, true)
    T.eq(widget.mark.shown, true)
    -- the state does not depend on the client flipping the CheckButton before OnClick runs
    widget.button.scripts.OnClick(widget.button, "LeftButton", false)
    T.eq(seen, { true, false, false })
    T.eq({ widget.button.checked, widget.mark.shown }, { false, false })
    widget.button.scripts.OnClick(widget.button, "LeftButton", false)
    T.eq(seen[4], true)
    T.eq({ widget.button.checked, widget.mark.shown }, { true, true })
    seen = { true, false }
    -- replacing the handler does not stack scripts
    local second = 0
    toolkit:on(widget, "toggle", function() second = second + 1 end)
    W.click(widget.button)
    T.eq(#seen, 2)
    T.eq(second, 1)
    T.eq(W.scriptCount(widget.button), 1)
end)

T.test("icon widget: allowlisted names, item icons, anything else is the question mark", function()
    local toolkit = newToolkit()
    local root = toolkit:createRoot("p")
    local widget = toolkit:create(root, "icon", "k#icon")
    toolkit:setProps(widget, { texture = "gold", size = 16 })
    T.eq(widget.texture.texture, Toolkit.ICONS.gold)
    toolkit:setProps(widget, { texture = "Interface\\Icons\\Anything", size = 16 })
    T.eq(widget.texture.texture, Toolkit.ICONS.question, "raw paths are not accepted")
    toolkit:setProps(widget, { itemId = 3858, size = 16 })
    T.eq(widget.texture.texture, 134579)
    toolkit:setProps(widget, { itemId = 424242, size = 16 })
    T.eq(widget.texture.texture, Toolkit.ICONS.question)
    toolkit:setProps(widget, { texture = 135240 })
    T.eq(widget.texture.texture, 135240, "a file id from the data source is drawn as is")
    toolkit:setProps(widget, { texture = W.secret() })
    T.eq(widget.texture.texture, Toolkit.ICONS.question)
end)

T.test("rect widget: flat colour with a theme default", function()
    local toolkit = newToolkit()
    local root = toolkit:createRoot("p")
    local widget = toolkit:create(root, "rect", "k#bg")
    toolkit:setProps(widget, { color = { r = 0.1, g = 0.2, b = 0.3, a = 0.4 } })
    T.eq(widget.texture.color, { 0.1, 0.2, 0.3, 0.4 })
    toolkit:setProps(widget, {})
    T.eq(widget.texture.color, Toolkit.THEME.rect)
    toolkit:setRect(widget, 0, 5, 100, 1)
    T.eq({ widget.frame.width, widget.frame.height }, { 100, 1 })
end)

T.test("click event works on any widget and only for the left button", function()
    local toolkit = newToolkit()
    local root = toolkit:createRoot("p")
    local widget = toolkit:create(root, "text", "k")
    T.eq(widget.frame.mouseEnabled, false, "widgets do not eat the mouse unless asked to")
    local clicks = 0
    toolkit:on(widget, "click", function() clicks = clicks + 1 end)
    T.eq(widget.frame.mouseEnabled, true)
    W.mouseUp(widget.frame, "LeftButton")
    W.mouseUp(widget.frame, "RightButton")
    T.eq(clicks, 1)
    T.raises(function() toolkit:on(widget, "explode", function() end) end)
    T.raises(function() toolkit:on(widget, "click", "not a function") end)
end)

T.test("release hides, clears anchors and scripts, resets state and pools the widget", function()
    local toolkit = newToolkit()
    local root = toolkit:createRoot("p")
    local kinds = { "text", "bar", "check", "icon", "rect" }
    local first = {}
    for i = 1, #kinds do
        local widget = toolkit:create(root, kinds[i], "a#" .. kinds[i])
        first[kinds[i]] = widget
        toolkit:setProps(widget, {
            text = "old", label = "old", checked = true, value = 5, max = 10, texture = "gold",
            color = { r = 1, g = 0, b = 0, a = 1 },
        })
        toolkit:setRect(widget, 1, 2, 30, 40)
        toolkit:on(widget, "click", function() T.fail("a released widget fired " .. kinds[i]) end)
    end
    toolkit:on(first.check, "toggle", function() T.fail("a released check fired toggle") end)
    T.eq(toolkit.liveWidgets, 5)
    local framesBefore = #W.frames

    for i = 1, #kinds do
        local widget = first[kinds[i]]
        toolkit:release(widget)
        T.eq(widget.frame.shown, false, kinds[i] .. " hidden")
        T.eq(#widget.frame.points, 0, kinds[i] .. " anchors cleared")
        T.eq(W.scriptCount(widget.frame), 0, kinds[i] .. " scripts cleared")
        T.eq(widget.frame.mouseEnabled, false, kinds[i] .. " mouse off")
        T.ok(widget.frame.parent == toolkit.limbo, kinds[i] .. " parked under the hidden parent")
        T.eq(widget.root, nil)
        T.eq(widget.key, nil)
        T.eq(next(widget.handlers), nil)
    end
    T.eq(W.scriptCount(first.check.button), 0, "check button script cleared")
    T.eq(first.check.button.checked, false)
    T.eq(first.check.mark.shown, false)
    T.eq(first.check.fontString.text, "")
    T.eq(first.text.fontString.text, "")
    T.eq(first.bar.fontString.text, "")
    T.eq(first.bar.frame.value, 0)
    T.eq(first.icon.texture.texture, nil)
    T.eq(first.rect.texture.color, Toolkit.THEME.rect)
    T.eq(toolkit.liveWidgets, 0)
    T.eq(next(root.widgets), nil)
    toolkit:release(first.text)                            -- releasing twice is harmless
    T.eq(#toolkit.pools.text, 1)

    -- the pooled frames are reused, nothing new is created, and no old handler survives
    for i = 1, #kinds do
        local again = toolkit:create(root, kinds[i], "b#" .. kinds[i])
        T.ok(again == first[kinds[i]], kinds[i] .. " came from the pool")
        T.eq(again.key, "b#" .. kinds[i])
        T.ok(again.frame.parent == root.content)
        T.eq(again.frame.shown, true)
    end
    T.eq(#W.frames, framesBefore, "no new frames")
    T.eq(toolkit.built.text, 1)
    W.click(first.check.button)                            -- would T.fail through a leaked handler
    W.mouseUp(first.text.frame, "LeftButton")
    -- a released handle is inert
    toolkit:release(first.rect)
    toolkit:setProps(first.rect, { color = { r = 1, g = 1, b = 1, a = 1 } })
    toolkit:setRect(first.rect, 9, 9, 9, 9)
    T.eq(first.rect.texture.color, Toolkit.THEME.rect)
    T.eq(#first.rect.frame.points, 0)
end)

T.test("create rejects unknown kinds and dead roots", function()
    local toolkit = newToolkit()
    local root = toolkit:createRoot("p")
    T.raises(function() toolkit:create(root, "button", "k") end)
    T.raises(function() toolkit:create(nil, "text", "k") end)
    toolkit:destroyRoot(root)
    T.raises(function() toolkit:create(root, "text", "k") end)
    T.raises(function() toolkit:createRoot("") end)
    T.raises(function() toolkit:createRoot(42) end)
end)

T.test("destroyRoot releases its widgets and pools the window; no scripts are left behind", function()
    local toolkit = newToolkit()
    local root = toolkit:createRoot("p")
    local a = toolkit:create(root, "text", "a")
    local b = toolkit:create(root, "check", "b")
    local frame = root.frame
    T.eq(W.scriptCount(frame), 2, "drag scripts while alive")
    toolkit:destroyRoot(root)
    T.eq(a.released, true)
    T.eq(b.released, true)
    T.eq(frame.shown, false)
    T.eq(#frame.points, 0)
    T.eq(W.scriptCount(frame), 0)
    T.eq(toolkit:getRoot("p"), nil)
    T.eq(toolkit.liveWidgets, 0)
    toolkit:destroyRoot(root)                              -- twice is harmless
    toolkit:setRootProps(root, { title = "late" })         -- so are late calls
    toolkit:setRootSize(root, 10, 10)
    local again = toolkit:createRoot("q")
    T.ok(again.frame == frame, "the window frame is reused")
    T.eq(again.titleText.text, "")
    T.eq(toolkit.built.root, 1)
    -- creating the same panel id twice replaces the first window
    local replaced = toolkit:createRoot("q")
    T.eq(again.alive, false)
    T.ok(toolkit:getRoot("q") == replaced)
end)

T.test("dragging saves a top left position per panel and re-anchors by it", function()
    local prefs = { p = { locked = false, hidden = false } }
    local toolkit = newToolkit(prefs)
    local root = toolkit:createRoot("p")
    T.eq(prefs.p.x, nil, "the default position is not saved")
    T.ok(W.drag(root.frame, 300, 500))
    T.eq({ prefs.p.point, prefs.p.x, prefs.p.y }, { "TOPLEFT", 300, 500 })
    T.eq(#root.frame.points, 1)
    local p = anchor(root.frame)
    T.eq({ p.point, p.relativePoint, p.x, p.y }, { "TOPLEFT", "BOTTOMLEFT", 300, 500 })
    T.ok(p.relativeTo == UIParent)
    -- a new session (new window for the same id) restores it
    toolkit:destroyRoot(root)
    local restored = toolkit:createRoot("p")
    p = anchor(restored.frame)
    T.eq({ p.point, p.relativePoint, p.x, p.y }, { "TOPLEFT", "BOTTOMLEFT", 300, 500 })
    T.eq(restored.frame:GetLeft(), 300)
    T.eq(restored.frame:GetTop(), 500)
end)

T.test("a locked window cannot be dragged and lets clicks through", function()
    local prefs = { p = { locked = true, hidden = false } }
    local toolkit = newToolkit(prefs)
    local root = toolkit:createRoot("p")
    T.eq(root.frame.mouseEnabled, false)
    T.eq(W.drag(root.frame, 300, 500), false)
    T.eq(prefs.p.x, nil)
    toolkit:setLocked("p", false)
    T.eq(prefs.p.locked, false)
    T.eq(root.frame.mouseEnabled, true)
    T.ok(W.drag(root.frame, 10, 700))
    toolkit:setLocked(nil, true)                           -- every window
    T.eq(prefs.p.locked, true)
    T.eq(root.frame.mouseEnabled, false)
    -- the script itself also refuses when locked, whatever the mouse state
    root.frame.mouseEnabled = true
    T.eq(W.drag(root.frame, 1, 1), false)
    T.eq({ prefs.p.x, prefs.p.y }, { 10, 700 })
end)

T.test("windows that were never moved cascade instead of stacking exactly", function()
    local toolkit = newToolkit()
    local a = toolkit:createRoot("a")
    local b = toolkit:createRoot("b")
    T.ok(a.frame:GetLeft() ~= b.frame:GetLeft())
    T.ok(a.frame:GetTop() > b.frame:GetTop(), "the second window opens lower")
    local left = a.frame:GetLeft()
    toolkit:destroyAll()
    T.eq(toolkit:createRoot("a").frame:GetLeft(), left, "same place after a rebuild")
end)

T.test("visibility is persisted per panel and applied when the window is created", function()
    local prefs = { p = { locked = false, hidden = true }, q = { locked = false, hidden = false } }
    local toolkit = newToolkit(prefs)
    local root = toolkit:createRoot("p")
    T.eq(root.frame.shown, false)
    T.eq(toolkit:isShown("p"), false)
    toolkit:setShown("p", true)
    T.eq(prefs.p.hidden, false)
    T.eq(root.frame.shown, true)
    toolkit:setShown("q", false)                           -- no window yet: remembered for later
    T.eq(prefs.q.hidden, true)
    T.eq(toolkit:createRoot("q").frame.shown, false)
    toolkit:setShown(nil, true)
    T.eq(prefs.q.hidden, false)
end)

T.test("without a prefs callback the toolkit keeps private settings", function()
    local toolkit = newToolkit()
    local root = toolkit:createRoot("p")
    toolkit:setLocked("p", true)
    T.eq(root.frame.mouseEnabled, false)
    T.eq(toolkit:isShown("p"), true)
end)

T.test("measureText: single line, wrapped, rounded up, escaped like the widget", function()
    local toolkit = newToolkit()
    -- stub metrics: half the size per character wide, the size per line tall
    T.eq({ toolkit:measureText("Hello", 12, nil) }, { 30, 12 })
    T.eq({ toolkit:measureText("Hello", 11, nil) }, { 28, 11 }, "27.5 rounds up")
    T.eq({ toolkit:measureText("0123456789", 12, 40) }, { 40, 24 }, "60 wide wraps to two lines")
    T.eq({ toolkit:measureText("0123456789", 12, 100) }, { 60, 12 })
    T.eq({ toolkit:measureText("", 12, nil) }, { 0, 12 })
    T.eq({ toolkit:measureText("a|b", 12, nil) }, { 18, 12 }, "an escaped pipe is one character")
    T.eq({ toolkit:measureText(12345, 12, nil) }, { 30, 12 })
    -- a long single line is never clipped by an earlier wrapped measurement
    T.eq({ toolkit:measureText("0123456789", 12, nil) }, { 60, 12 })
    T.eq({ toolkit:measureText("Hello") }, { 30, 12 }, "size defaults to the theme size")
end)

T.test("measureText falls back to an estimate when the client reports no metrics", function()
    local toolkit = newToolkit()
    local FontString = W.classes.FontString
    local saved = {
        FontString.GetStringWidth, FontString.GetStringHeight, FontString.GetWrappedWidth,
        FontString.GetUnboundedStringWidth,
    }
    FontString.GetWrappedWidth, FontString.GetUnboundedStringWidth = nil, nil
    FontString.GetStringWidth = function() return 0 end
    FontString.GetStringHeight = function() return W.secret() end
    local ok, err = pcall(function()
        local width, height = toolkit:measureText("unmeasurable", 10, nil)
        T.ok(width > 0 and height >= 10)
        local wrappedWidth, wrappedHeight = toolkit:measureText("unmeasurable text here", 10, 50)
        T.ok(wrappedWidth <= 50 and wrappedHeight > 12)
    end)
    FontString.GetStringWidth, FontString.GetStringHeight = saved[1], saved[2]
    FontString.GetWrappedWidth, FontString.GetUnboundedStringWidth = saved[3], saved[4]
    if not ok then error(err, 0) end
end)

T.test("a missing font file falls back instead of leaving text without a font", function()
    local toolkit = newToolkit()
    local savedFont = STANDARD_TEXT_FONT
    STANDARD_TEXT_FONT = "Fonts\\NotInThisClient.ttf"
    W.missingFonts["Fonts\\NotInThisClient.ttf"] = true
    local ok, err = pcall(function()
        local root = toolkit:createRoot("p")
        local widget = toolkit:create(root, "text", "k")
        toolkit:setProps(widget, { text = "still readable", size = 14 })
        T.eq(widget.fontString.font, Toolkit.THEME.fallbackFont)
        T.eq(widget.fontString.text, "still readable")
        -- and with every font file missing, the built-in font object is used
        W.missingFonts[Toolkit.THEME.fallbackFont] = true
        local other = toolkit:create(root, "text", "k2")
        toolkit:setProps(other, { text = "last resort", size = 14 })
        T.eq(other.fontString.font, "FontObject")
    end)
    STANDARD_TEXT_FONT = savedFont
    if not ok then error(err, 0) end
end)

T.test("schedule coalesces into one timer and runs each function once", function()
    local toolkit, errors = newToolkit()
    local log = {}
    local function a() log[#log + 1] = "a" end
    local function b() log[#log + 1] = "b" end
    toolkit:schedule(a)
    toolkit:schedule(b)
    toolkit:schedule(a)
    T.eq(W.pendingTimers(), 1, "one timer for the whole frame")
    T.eq(log, {}, "nothing runs synchronously")
    W.advance(0)
    T.eq(log, { "a", "b" })
    T.eq(W.pendingTimers(), 0)
    -- scheduling from inside a callback runs on the next frame, not in the same pass
    local function again() log[#log + 1] = "again" end
    toolkit:schedule(function()
        log[#log + 1] = "first"
        toolkit:schedule(again)
    end)
    W.advance(0)
    T.eq(log, { "a", "b", "first", "again" })
    -- one failing callback does not stop the others and is reported
    toolkit:schedule(function() error("boom") end)
    toolkit:schedule(a)
    W.advance(0)
    T.eq(log[#log], "a")
    T.eq(#errors, 1)
    T.ok(string.find(errors[1], "boom", 1, true))
    T.raises(function() toolkit:schedule("nope") end)
end)

T.test("schedule falls back to one OnUpdate when C_Timer is missing", function()
    local toolkit = newToolkit()
    local saved = C_Timer
    C_Timer = nil
    local ran = 0
    local ok, err = pcall(function()
        toolkit:schedule(function() ran = ran + 1 end)
        toolkit:schedule(function() ran = ran + 1 end)
        T.eq(ran, 0)
        W.update(0.016)
        T.eq(ran, 2)
        T.eq(W.scriptCount(toolkit.ticker), 0, "the OnUpdate is removed after the flush")
        W.update(0.016)
        T.eq(ran, 2)
    end)
    C_Timer = saved
    if not ok then error(err, 0) end
end)

T.test("a toggle handler that throws is contained and reported", function()
    local toolkit, errors = newToolkit()
    local root = toolkit:createRoot("p")
    local widget = toolkit:create(root, "check", "k")
    toolkit:on(widget, "toggle", function() error("bad handler") end)
    W.click(widget.button)
    T.eq(#errors, 1)
    T.eq(widget.mark.shown, true)
end)

T.test("destroyAll returns every window and widget to the pools", function()
    local toolkit = newToolkit()
    for i = 1, 3 do
        local root = toolkit:createRoot("panel" .. i)
        toolkit:create(root, "text", "t")
        toolkit:create(root, "bar", "b")
    end
    toolkit:destroyAll()
    T.eq(toolkit.liveWidgets, 0)
    T.eq(next(toolkit.roots), nil)
    T.eq(#toolkit.rootPool, 3)
    T.eq(#toolkit.pools.text, 3)
    T.eq(#toolkit.pools.bar, 3)
end)

-- native look ----------------------------------------------------------------------------

local function fourNumbers(list)
    return { list[1], list[2], list[3], list[4] }
end

T.test("windows wear the tooltip border: gold while unlocked, silver once locked", function()
    local prefs = { p = { locked = false, hidden = false } }
    local toolkit = newToolkit(prefs)
    local root = toolkit:createRoot("p")
    local THEME = Toolkit.THEME
    T.eq(#root.edges, 8, "four corners and four edges")
    for i = 1, 8 do
        local piece = root.edges[i]
        T.eq(piece.texture, THEME.windowBorder)
        T.eq(#piece.texCoord, 8, "cut with the eight-number SetTexCoord")
        T.eq(fourNumbers(piece.vertexColor), THEME.borderUnlocked)
    end
    -- drawn around the frame, so the window keeps its size
    local corner = root.edges[1]
    T.ok(anchor(corner).relativeTo == root.frame)
    T.eq({ anchor(corner).x, anchor(corner).y }, { -THEME.windowBorderOutset, THEME.windowBorderOutset })
    toolkit:setLocked("p", true)
    for i = 1, 8 do T.eq(fourNumbers(root.edges[i].vertexColor), THEME.borderLocked) end
end)

T.test("all text carries the game's one-pixel drop shadow", function()
    local toolkit = newToolkit()
    local root = toolkit:createRoot("p")
    T.eq(root.titleText.shadowOffset, { 1, -1 })
    local text = toolkit:create(root, "text", "k#t")
    toolkit:setProps(text, { text = "Hello", size = 14 })
    T.eq(text.fontString.shadowOffset, { 1, -1 })
    T.eq(text.fontString.shadowColor, Toolkit.THEME.shadow)
    local bar = toolkit:create(root, "bar", "k#b")
    T.eq(bar.fontString.shadowOffset, { 1, -1 })
end)

T.test("bars get a dark backing in their own colour and a black outline", function()
    local toolkit = newToolkit()
    local root = toolkit:createRoot("p")
    local bar = toolkit:create(root, "bar", "k#b")
    toolkit:setProps(bar, { value = 1, max = 2, color = { r = 0.8, g = 0.4, b = 0, a = 1 } })
    T.eq(bar.frame.barColor, { 0.8, 0.4, 0, 1 })
    local k = Toolkit.THEME.barBackdrop
    T.eq(bar.background.color, { 0.8 * k, 0.4 * k, 0, 1 })
    T.eq(#bar.outline, 4)
    for i = 1, 4 do T.eq(bar.outline[i].color, Toolkit.THEME.outline) end
end)

T.test("item icons are framed, coin glyphs and portraits are not", function()
    local toolkit = newToolkit()
    local root = toolkit:createRoot("p")
    local icon = toolkit:create(root, "icon", "k#i")
    toolkit:setProps(icon, { texture = "gold" })
    T.eq(icon.outline[1].shown, false)
    toolkit:setProps(icon, { texture = 134400 })
    T.eq(icon.outline[1].shown, true)
    toolkit:setProps(icon, { portrait = "player" })
    T.eq(icon.outline[1].shown, false)
    toolkit:setProps(icon, { texture = 134400 })
    toolkit:release(icon)
    T.eq(icon.outline[1].shown, false, "a pooled icon starts unframed")
end)

T.test("tick boxes press like the game's and sliders sit on the options-menu track", function()
    local toolkit = newToolkit()
    local root = toolkit:createRoot("p")
    local THEME = Toolkit.THEME
    local check = toolkit:create(root, "check", "k#c")
    T.eq(check.button.normalTexture, THEME.checkBoxTexture)
    T.eq(check.button.pushedTexture, THEME.checkPushedTexture)
    local slider = toolkit:create(root, "slider", "k#s")
    local seen = {}
    for _, region in ipairs(W.regions) do
        if region.parent == slider.frame and region.texture then seen[region.texture] = (seen[region.texture] or 0) + 1 end
    end
    T.eq(seen[THEME.sliderBorder], 8)
    T.eq(seen[THEME.sliderBackground], 1)
    T.eq(slider.track.height, THEME.sliderTrack)
end)
