-- groups: openui,library,framecraft
-- load: tests/lua/addon/wow_stubs.lua, addon/FrameCraft/files.txt
-- Native timers (docs/spec.md section 7): a timer key from a query row reaches the toolkit,
-- which hands the game's own duration object to the status bar. In combat the times are
-- secret; the stub's secrets raise on any comparison, arithmetic or concatenation, so a leak
-- into addon code fails these tests.
local _, ns, T = ...
local W = WowStubs
local Addon = ns.FrameCraft.Addon
local Toolkit = Addon.NativeToolkit
local Timers = Addon.Timers

local function setup()
    W.reset()
    local errors = {}
    local toolkit = Toolkit.new({
        onError = function(where, err) errors[#errors + 1] = where .. ": " .. tostring(err) end,
        readTimer = Timers.read,
    })
    local root = toolkit:createRoot("p")
    return toolkit, root, errors
end

local function timerWidget(toolkit, root, key)
    local widget = toolkit:create(root, "timer", "t#timer")
    toolkit:setProps(widget, { timer = key, color = { r = 1, g = 0.5, b = 0, a = 1 } })
    return widget
end

T.test("Timers.read: a running cooldown gives the game's duration object and plain times", function()
    W.reset()
    local state = Timers.read("cooldown:853")
    T.eq({ state.status, state.fill, state.remaining, state.total }, { "running", true, 60, 60 })
    T.ok(W.isDuration(state.duration))
    T.eq(Timers.read("cooldown:635").status, "ready", "the global cooldown is not a cooldown")
    T.eq(Timers.read("cooldown:999").status, "unknown")
    T.eq(Timers.read("nonsense").status, "unknown")
    T.eq(Timers.read(nil).status, "unknown")
end)

T.test("a running cooldown drives the bar from the duration object and shows the time", function()
    local toolkit, root, errors = setup()
    local widget = timerWidget(toolkit, root, "cooldown:853")
    T.eq(errors, {})
    local timer = widget.frame.timer
    T.ok(timer and W.isDuration(timer.duration), "SetTimerDuration got the game's object")
    T.eq(timer.direction, Enum.StatusBarTimerDirection.ElapsedTime, "a cooldown fills up")
    T.eq(widget.fontString:GetText(), "1m 00s")
    T.eq(widget.frame.barColor, { 1, 0.5, 0, 1 })
    W.advance(1.5)
    T.eq(widget.fontString:GetText(), "59s", "refreshed by the ticker")
end)

T.test("in combat the secret time goes to the widgets and never through addon code", function()
    local toolkit, root, errors = setup()
    W.combat = true
    local widget = timerWidget(toolkit, root, "cooldown:853")
    W.advance(1)
    T.eq(errors, {})
    T.ok(W.isDuration(widget.frame.timer.duration))
    T.ok(W.isSecret(widget.fontString:GetText()), "the client formats the hidden seconds")
    T.eq(widget.fontString.formatted.format, "%.0fs")
    T.eq(toolkit:timerReport(), { total = 1, native = 1, plain = 0, ready = 0, unknown = 0 })
end)

T.test("ready shows a full bar and Ready; hidden flags show unknown", function()
    local toolkit, root, errors = setup()
    local ready = timerWidget(toolkit, root, "cooldown:635")
    T.eq(ready.fontString:GetText(), "Ready")
    T.eq(ready.frame.timer.direction, Enum.StatusBarTimerDirection.RemainingTime, "held full")
    W.game.spells["Hammer of Justice"].flagsHidden = true
    W.combat = true
    local hidden = timerWidget(toolkit, root, "cooldown:853")
    T.eq(hidden.fontString:GetText(), "--")
    T.eq(hidden.frame.timer.direction, Enum.StatusBarTimerDirection.ElapsedTime, "held empty")
    T.eq(errors, {})
end)

T.test("a cooldown that ends turns Ready on the next tick, without a repaint", function()
    local toolkit, root = setup()
    local widget = timerWidget(toolkit, root, "cooldown:853")
    W.advance(60.5)
    T.eq(widget.fontString:GetText(), "Ready")
end)

T.test("released timers stop ticking and the ticker stops with the last one", function()
    local toolkit, root = setup()
    local a = timerWidget(toolkit, root, "cooldown:853")
    local b = timerWidget(toolkit, root, "cooldown:633")
    T.eq(toolkit:timerReport().total, 2)
    toolkit:release(a)
    T.eq(toolkit:timerReport().total, 1)
    T.eq(a.fontString:GetText(), "")
    toolkit:release(b)
    T.ok(toolkit.timerTicker == nil, "no ticker without timers")
    -- A pooled timer comes back as a timer only, and takes its new key.
    local c = timerWidget(toolkit, root, "cooldown:635")
    T.ok(c == a or c == b)
    T.eq(c.fontString:GetText(), "Ready")
end)

T.test("without SetTimerDuration the bar falls back to plain times, or unknown", function()
    local toolkit, root = setup()
    local saved = W.classes.StatusBar.SetTimerDuration
    W.classes.StatusBar.SetTimerDuration = nil
    local ok, err = pcall(function()
        local widget = timerWidget(toolkit, root, "cooldown:853")
        T.eq({ widget.frame:GetMinMaxValues() }, { 0, 60 })
        T.eq(widget.frame:GetValue(), 0)
        T.eq(toolkit:timerReport().plain, 1)
        W.combat = true
        W.advance(0.2)
        T.eq(toolkit:timerReport().unknown, 1, "secret times and no native timer: unknown")
    end)
    W.classes.StatusBar.SetTimerDuration = saved
    if not ok then error(err, 0) end
end)

T.test("the Timer component passes only the key; status reports the timers", function()
    W.reset()
    local program = [[
root = Panel("Cooldowns", [timers])
timers = Column(@Each(cd.rows, "c", Timer(c.name, c.timer, c.ready ? "green" : "orange", c.icon)))
cd = Query("cooldowns", {spells: ["Hammer of Justice", "Holy Light"]}, {rows: []})
]]
    local toolkit = Toolkit.new({ readTimer = Timers.read })
    local data = Addon.NativeData.new({})
    local errors = {}
    local panel = ns.FrameCraft.Renderer.new({
        panelId = "cd", title = "Cooldowns", library = ns.FrameCraftLibrary, toolkit = toolkit,
        data = data, store = {}, onError = function(m) errors[#errors + 1] = tostring(m) end,
    })
    panel:append(program)
    panel:finish()
    W.advance(0.1)
    T.eq(errors, {})
    T.eq(toolkit:timerReport(), { total = 2, native = 1, plain = 0, ready = 1, unknown = 0 })
end)

-- Unit bars --------------------------------------------------------------------------------

local function unitWidget(toolkit, root, key)
    local widget = toolkit:create(root, "unitbar", "u#unit")
    toolkit:setProps(widget, { unit = key })
    return widget
end

local function unitSetup()
    W.reset()
    local errors = {}
    local toolkit = Toolkit.new({
        onError = function(where, err) errors[#errors + 1] = where .. ": " .. tostring(err) end,
        readUnit = Timers.readUnit,
    })
    return toolkit, toolkit:createRoot("u"), errors
end

T.test("readUnit takes only listed unit tokens and the two kinds", function()
    W.reset()
    T.eq(Timers.readUnit("health:player"), { status = "known", value = 3420, max = 4211 })
    T.eq(Timers.readUnit("power:party1").status, "known")
    T.eq(Timers.readUnit("health:party3").status, "unknown", "no third party member")
    for _, bad in ipairs({ "health:mouseover", "health:raid41", "mana:player", "health:", "x", "" }) do
        T.eq(Timers.readUnit(bad).status, "unknown", bad)
    end
end)

T.test("a unit bar shows plain values as text and fills the bar", function()
    local toolkit, root, errors = unitSetup()
    local widget = unitWidget(toolkit, root, "health:player")
    T.eq(errors, {})
    T.eq({ widget.frame:GetMinMaxValues() }, { 0, 4211 })
    T.eq(widget.frame:GetValue(), 3420)
    T.eq(widget.fontString:GetText(), "3,420 / 4,211")
    W.game.player.health = 2000
    W.advance(0.1)
    T.eq(widget.frame:GetValue(), 2000, "refreshed by the ticker")
end)

T.test("hidden health goes straight to the bar and the client's text", function()
    local toolkit, root, errors = unitSetup()
    W.game.group.party[1].health = function() return W.secret() end
    local widget = unitWidget(toolkit, root, "health:party1")
    T.eq(errors, {})
    T.ok(W.isSecret(widget.frame:GetValue()), "the secret reached SetValue untouched")
    T.ok(W.isSecret(widget.fontString:GetText()))
    T.eq(widget.fontString.formatted.format, "%d / %d")
    T.eq(toolkit:timerReport("unitbar"), { total = 1, native = 1, plain = 0, ready = 0, unknown = 0 })
    T.eq(toolkit:timerReport().total, 0, "unit bars are not counted as timers")
end)

T.test("a missing unit reads --, and the bar recovers when it appears", function()
    local toolkit, root = unitSetup()
    local widget = unitWidget(toolkit, root, "health:pet")
    T.eq(widget.fontString:GetText(), "--")
    W.game.pet = { name = "Wolf", level = 38, xp = 1, xpMax = 2, health = 150, healthMax = 200 }
    W.advance(0.1)
    T.eq(widget.fontString:GetText(), "150 / 200")
    toolkit:release(widget)
    T.ok(toolkit.timerTicker == nil)
end)

T.test("UnitBar builds the key from unit and kind and colours by kind", function()
    W.reset()
    local toolkit = Toolkit.new({ readUnit = Timers.readUnit })
    local errors = {}
    local panel = ns.FrameCraft.Renderer.new({
        panelId = "u", title = "Party", library = ns.FrameCraftLibrary, toolkit = toolkit,
        data = Addon.NativeData.new({}), store = {},
        onError = function(m) errors[#errors + 1] = tostring(m) end,
    })
    panel:append([[
root = Panel("Party", [me, mana, members])
me = UnitBar("Health", "player")
mana = UnitBar("Mana", "player", "power")
members = Column(@Each(party.rows, "m", UnitBar(m.name, m.unit, "health", "red")))
party = Query("group", {}, {rows: []})
]])
    panel:finish()
    W.advance(0.1)
    T.eq(errors, {})
    T.eq(toolkit:timerReport("unitbar").total, 5)
    T.eq(toolkit:timerReport("unitbar").plain, 5)
end)

T.test("aura timers: the game's aura duration drains the bar, also in combat", function()
    local toolkit, root, errors = setup()
    local state = Timers.read("aura:player:19838")
    T.eq({ state.status, state.fill, state.remaining, state.total }, { "running", false, 125, 300 })
    T.ok(W.isDuration(state.duration))
    T.eq(Timers.read("aura:player:465").status, "steady", "Devotion Aura has no duration")
    T.eq(Timers.read("aura:player:1").status, "unknown", "an aura that is gone")
    T.eq(Timers.read("aura:boss1:19838").status, "unknown", "only listed units")
    local widget = timerWidget(toolkit, root, "aura:player:19838")
    T.eq(widget.frame.timer.direction, Enum.StatusBarTimerDirection.RemainingTime, "a buff drains")
    T.eq(widget.fontString:GetText(), "2m 05s")
    local lasting = toolkit:create(root, "timer", "t2#timer")
    toolkit:setProps(lasting, { timer = "aura:player:465" })
    T.eq({ select(2, lasting.frame:GetMinMaxValues()), lasting.frame:GetValue() ~= nil }, { 1, true })
    T.eq(lasting.fontString:GetText(), "")
    W.combat = true
    local fighting = toolkit:create(root, "timer", "t3#timer")
    toolkit:setProps(fighting, { timer = "aura:player:19838" })
    W.advance(1)
    T.ok(W.isDuration(fighting.frame.timer.duration), "hidden times still reach the bar")
    T.eq(errors, {})
end)

T.test("the auras query gives each row a timer key", function()
    W.reset()
    local d = Addon.NativeData.new({})
    local rows = d:query("auras", {}).rows
    T.eq({ rows[1].timer, rows[2].timer }, { "aura:player:19838", "aura:player:465" })
    W.combat = true
    T.eq(d:query("auras", {}).rows[1].timer, "aura:player:19838", "the key stays in combat")
    d:destroy()
end)

T.test("auras the game hides in combat keep their rows and count down from what was seen", function()
    local toolkit, root, errors = setup()
    local list = W.game.auras.player.HELPFUL
    list[#list + 1] = { name = "Seal of Fury", id = 20164, icon = 135924, duration = 30, expires = 24,
        combatHidden = true }
    list[#list + 1] = { name = "Righteous Fury", id = 25780, icon = 135962, duration = 1800, expires = 1400,
        combatHidden = true }
    local d = Addon.NativeData.new({})
    local function names()
        local out = {}
        for _, row in ipairs(d:query("auras", {}).rows) do out[#out + 1] = row.name end
        return table.concat(out, ",")
    end
    T.eq(names(), "Blessing of Might,Devotion Aura,Seal of Fury,Righteous Fury")
    W.combat = true
    T.eq(names(), "Blessing of Might,Devotion Aura,Seal of Fury,Righteous Fury", "still there in combat")
    local seal = Timers.read("aura:player:20164")
    T.eq({ seal.status, seal.remaining, seal.total }, { "running", 24, 30 })
    local widget = toolkit:create(root, "icon", "i#icon")
    toolkit:setProps(widget, { texture = 135924, timer = "aura:player:20164" })
    T.eq(widget.timerStatus, "plain", "the icon counts down from the remembered expiry")
    -- Past its known expiry a hidden aura is dropped; out of combat a nil read is the truth.
    W.advance(30)
    T.eq(names(), "Blessing of Might,Devotion Aura,Righteous Fury")
    W.combat = false
    table.remove(list)   -- Righteous Fury really ends
    T.eq(names(), "Blessing of Might,Devotion Aura,Seal of Fury")
    T.eq(errors, {})
end)

T.test("a buff first cast during a fight is counted from the cast, with the length seen before", function()
    local toolkit, root, errors = setup()
    W.game.spells["Seal of Fury"] = { id = 20164, icon = 135924, start = 0, duration = 0 }
    W.game.spells["Blessing of Kings"] = { id = 20217, icon = 135995, start = 0, duration = 0 }
    local list = W.game.auras.player.HELPFUL
    local d = Addon.NativeData.new({})
    local function names()
        local out = {}
        for _, row in ipairs(d:query("auras", {}).rows) do out[#out + 1] = row.name end
        return table.concat(out, ",")
    end
    -- Seen once out of combat: its length (30 s) is learned. Then it runs out.
    list[#list + 1] = { name = "Seal of Fury", id = 20164, instance = 901, icon = 135924, duration = 30,
        expires = 10, combatHidden = true }
    names()
    table.remove(list)
    T.eq(names(), "Blessing of Might,Devotion Aura")
    -- In combat it is cast again; the game hides the new aura.
    W.combat = true
    list[#list + 1] = { name = "Seal of Fury", id = 20164, instance = 902, icon = 135924, duration = 30,
        expires = 30, combatHidden = true }
    W.fire("UNIT_SPELLCAST_SENT", "player", "", "guid-1", 20164)
    W.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid-1", 20164)
    local rows = d:query("auras", {}).rows
    T.eq({ rows[3].name, rows[3].icon, rows[3].timer, rows[3].remainingSeconds }, { "Seal of Fury", 135924,
        "cast:20164", 30 })
    local widget = toolkit:create(root, "icon", "i#icon")
    toolkit:setProps(widget, { texture = 135924, timer = "cast:20164" })
    T.eq(widget.timerStatus, "plain")
    -- A spell never seen as a buff, or cast on someone else, adds nothing.
    W.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid-2", 20217)
    W.fire("UNIT_SPELLCAST_SENT", "player", "Amy Smith", "guid-3", 20164)
    W.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid-3", 20164)
    T.eq(names(), "Blessing of Might,Devotion Aura,Seal of Fury")
    W.advance(31)
    T.eq(names(), "Blessing of Might,Devotion Aura", "ends when its length is up")
    T.eq(Timers.read("cast:20164").status, "unknown")
    T.eq(errors, {})
end)
