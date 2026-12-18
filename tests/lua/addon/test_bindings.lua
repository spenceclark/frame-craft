-- groups:
-- load: tests/lua/addon/wow_stubs.lua, addon/FrameCraft/files.txt
-- The native data source (docs/contracts.md section 5.2) against the WoW stubs.
local _, ns, T = ...
local W = WowStubs
local Addon = ns.FrameCraft.Addon
local Data = Addon.NativeData

local live = {}

local function newData()
    for i = 1, #live do live[i]:destroy() end              -- earlier tests leave no listeners
    live = {}
    W.reset()
    local errors = {}
    local data = Data.new({
        onError = function(where, err) errors[#errors + 1] = where .. ": " .. tostring(err) end,
    })
    live[1] = data
    return data, errors
end

-- Run fn with a global temporarily replaced, restoring it even when an assertion fails.
local function withGlobal(name, value, fn)
    local saved = _G[name]
    _G[name] = value
    local ok, err = pcall(fn)
    _G[name] = saved
    if not ok then error(err, 0) end
end

T.test("money is copper as a plain number", function()
    local data = newData()
    T.eq(data:get("money"), 1234567)
    W.game.money = 0
    T.eq(data:get("money"), 0, "a real zero is a value")
end)

T.test("money is unknown, never 0, when the value is secret or missing", function()
    local data, errors = newData()
    W.game.money = W.secret()
    T.eq(data:get("money"), nil)
    W.game.money = nil
    T.eq(data:get("money"), nil)
    W.game.money = "12"
    T.eq(data:get("money"), nil)
    W.game.money = -1
    T.eq(data:get("money"), nil)
    withGlobal("GetMoney", nil, function() T.eq(data:get("money"), nil) end)
    withGlobal("GetMoney", function() error("api exploded") end, function()
        T.eq(data:get("money"), nil)
    end)
    T.eq(#errors, 1, "an API error is reported once, not raised")
end)

T.test("bags counts used and total slots over every equipped bag", function()
    local data = newData()
    T.eq(data:get("bags"), { used = 20, total = 30 })
    W.game.bags[4] = { slots = 6, free = 6 }
    T.eq(data:get("bags"), { used = 20, total = 36 })
    W.game.bags[5] = { slots = 100, free = 100 }           -- beyond NUM_BAG_SLOTS: not a bag
    T.eq(data:get("bags"), { used = 20, total = 36 })
end)

T.test("bags is unknown when any part of the answer is hidden or not loaded", function()
    local data = newData()
    W.game.bags[1].free = W.secret()
    T.eq(data:get("bags"), nil)
    W.game.bags[1].free = 0
    W.game.bags[1].slots = W.secret()
    T.eq(data:get("bags"), nil)
    W.game.bags = { [0] = { slots = 0, free = 0 } }
    T.eq(data:get("bags"), nil, "no slots at all means the bags are not loaded yet")
    W.game.bags = { [0] = { slots = nil, free = 0 } }
    T.eq(data:get("bags"), nil)
    W.game.bags = { [0] = { slots = 16, free = 20 } }
    T.eq(data:get("bags"), nil, "an impossible answer is not passed on")
    withGlobal("C_Container", nil, function() T.eq(data:get("bags"), nil) end)
end)

T.test("item gives count, name and icon", function()
    local data = newData()
    T.eq(data:get("item", 3858), { count = 12, name = "Mithril Ore", icon = 134579 })
    T.eq(data:get("item", 3858.0), { count = 12, name = "Mithril Ore", icon = 134579 })
end)

T.test("an item the client has not cached yet has a count and icon but no name", function()
    local data = newData()
    T.eq(data:get("item", 7912), { count = 0, icon = 135240 })
    W.game.items[7912].cached = true
    T.eq(data:get("item", 7912).name, "Solid Stone")
    T.eq(data:get("item", 999999), { count = 0 }, "an unknown id is simply not carried")
end)

T.test("item is unknown for a hidden count or an invalid id", function()
    local data = newData()
    W.game.items[3858].count = W.secret()
    T.eq(data:get("item", 3858), nil)
    W.game.items[3858].count = 5
    W.game.items[3858].name = W.secret()
    T.eq(data:get("item", 3858), { count = 5, icon = 134579 }, "a hidden name is just absent")
    T.eq(data:get("item", "3858"), nil)
    T.eq(data:get("item", 0), nil)
    T.eq(data:get("item", -4), nil)
    T.eq(data:get("item", 1.5), nil)
    T.eq(data:get("item", nil), nil)
    T.eq(data:get("item", W.secret()), nil)
end)

T.test("item falls back to the older global functions", function()
    local data = newData()
    withGlobal("C_Item", nil, function()
        T.eq(data:get("item", 3858), nil, "no API at all: unknown")
        withGlobal("GetItemCount", function() return 7 end, function()
            withGlobal("GetItemInfo", function()
                return "Old Ore", nil, nil, nil, nil, nil, nil, nil, nil, "Interface\\Icons\\Old"
            end, function()
                T.eq(data:get("item", 3858), { count = 7, name = "Old Ore", icon = "Interface\\Icons\\Old" })
            end)
        end)
    end)
end)

T.test("unknown and P1 topics are nil and never fire", function()
    local data = newData()
    T.eq(data:get("profession", "Mining"), nil)
    T.eq(data:get("reputation", 72), nil)
    T.eq(data:get("combat", nil), nil)
    T.eq(data:get(nil, nil), nil)
    local fired = 0
    local token = data:subscribe("profession", "Mining", function() fired = fired + 1 end)
    T.ok(token ~= nil, "subscribe still hands out a token")
    W.fire("PLAYER_ENTERING_WORLD")
    W.advance(1)
    T.eq(fired, 0)
    data:unsubscribe(token)
    data:unsubscribe(token)
    data:unsubscribe(nil)
    data:unsubscribe(12345)
    T.raises(function() data:subscribe("money", nil, "not a function") end)
end)

T.test("a burst of events is debounced into one notification per subscriber", function()
    local data = newData()
    local money, bags, ore = 0, 0, 0
    data:subscribe("money", nil, function() money = money + 1 end)
    data:subscribe("bags", nil, function() bags = bags + 1 end)
    data:subscribe("item", 3858, function() ore = ore + 1 end)
    W.fire("PLAYER_MONEY")
    W.fire("PLAYER_MONEY")
    W.fire("BAG_UPDATE_DELAYED")
    W.fire("PLAYER_MONEY")
    W.fire("BAG_UPDATE_DELAYED")
    T.eq({ money, bags, ore }, { 0, 0, 0 }, "nothing fires inside the event handler")
    T.eq(W.pendingTimers(), 1, "one shared timer")
    W.advance(0.05)
    T.eq({ money, bags, ore }, { 0, 0, 0 }, "still inside the debounce window")
    W.advance(0.05)
    T.eq({ money, bags, ore }, { 1, 1, 1 })
    T.eq(data.notifications, 1)
    W.advance(5)
    T.eq({ money, bags, ore }, { 1, 1, 1 }, "no further notification without an event")
    -- the next event starts a new window
    W.fire("PLAYER_MONEY")
    W.advance(0.1)
    T.eq({ money, bags, ore }, { 2, 1, 1 }, "only the topic that changed is notified")
end)

T.test("one event frame serves every subscription", function()
    local data = newData()
    local before = #W.frames
    for i = 1, 10 do
        data:subscribe("money", nil, function() end)
        data:subscribe("item", 3000 + i, function() end)
    end
    T.eq(#W.frames - before, 1)
end)

T.test("item info arriving later notifies only that item", function()
    local data = newData()
    local ore, stone = 0, 0
    data:subscribe("item", 3858, function() ore = ore + 1 end)
    data:subscribe("item", 7912, function() stone = stone + 1 end)
    W.fire("GET_ITEM_INFO_RECEIVED", 7912, true)
    W.advance(0.1)
    T.eq({ ore, stone }, { 0, 1 })
    W.fire("GET_ITEM_INFO_RECEIVED", W.secret(), true)      -- an id we cannot read: refresh all
    W.advance(0.1)
    T.eq({ ore, stone }, { 1, 2 })
    W.fire("BAG_UPDATE_DELAYED")
    W.advance(0.1)
    T.eq({ ore, stone }, { 2, 3 })
end)

T.test("entering the world refreshes every topic", function()
    local data = newData()
    local count = 0
    data:subscribe("money", nil, function() count = count + 1 end)
    data:subscribe("bags", nil, function() count = count + 1 end)
    data:subscribe("item", 3858, function() count = count + 1 end)
    W.fire("PLAYER_ENTERING_WORLD")
    W.advance(0.1)
    T.eq(count, 3)
    data:refresh()
    W.advance(0.1)
    T.eq(count, 6)
end)

T.test("unsubscribe stops notifications and releases the events", function()
    local data = newData()
    local a, b = 0, 0
    local first = data:subscribe("money", nil, function() a = a + 1 end)
    local second = data:subscribe("money", nil, function() b = b + 1 end)
    T.eq(data.frame:IsEventRegistered("PLAYER_MONEY"), true)
    data:unsubscribe(first)
    T.eq(data.frame:IsEventRegistered("PLAYER_MONEY"), true, "still needed by the other one")
    W.fire("PLAYER_MONEY")
    W.advance(0.1)
    T.eq({ a, b }, { 0, 1 })
    data:unsubscribe(second)
    T.eq(data.frame:IsEventRegistered("PLAYER_MONEY"), false)
    T.eq(data.frame:IsEventRegistered("PLAYER_ENTERING_WORLD"), false)
    T.eq(W.fire("PLAYER_MONEY"), 0, "nobody is listening any more")
    T.eq(next(data.eventRefs), nil)
end)

T.test("unsubscribing inside a notification is safe", function()
    local data = newData()
    local second
    local calls = 0
    data:subscribe("money", nil, function() data:unsubscribe(second) end)
    second = data:subscribe("money", nil, function() calls = calls + 1 end)
    W.fire("PLAYER_MONEY")
    W.advance(0.1)
    T.eq(calls, 0)
end)

T.test("a failing subscriber is contained and reported", function()
    local data, errors = newData()
    local reached = false
    data:subscribe("money", nil, function() error("subscriber bug") end)
    data:subscribe("money", nil, function() reached = true end)
    W.fire("PLAYER_MONEY")
    W.advance(0.1)
    T.ok(reached)
    T.eq(#errors, 1)
end)

T.test("an event name this client does not know is tolerated", function()
    local data, errors = newData()
    W.knownEvents.BAG_UPDATE_DELAYED = nil
    local ok, err = pcall(function()
        local fired = 0
        data:subscribe("bags", nil, function() fired = fired + 1 end)
        T.eq(#errors, 1, "reported, not raised")
        W.fire("PLAYER_ENTERING_WORLD")                    -- the other event still works
        W.advance(0.1)
        T.eq(fired, 1)
    end)
    W.knownEvents.BAG_UPDATE_DELAYED = true
    if not ok then error(err, 0) end
end)

T.test("without C_Timer the debounce runs on the event frame's OnUpdate", function()
    local data = newData()
    local fired = 0
    data:subscribe("money", nil, function() fired = fired + 1 end)
    withGlobal("C_Timer", nil, function()
        W.fire("PLAYER_MONEY")
        W.fire("PLAYER_MONEY")
        W.update(0.03)
        T.eq(fired, 0)
        W.update(0.08)
        T.eq(fired, 1)
        T.eq(data.frame.scripts.OnUpdate, nil, "the OnUpdate is removed once it has fired")
    end)
end)

T.test("destroy drops every subscription and event", function()
    local data = newData()
    local fired = 0
    data:subscribe("money", nil, function() fired = fired + 1 end)
    W.fire("PLAYER_MONEY")
    data:destroy()
    W.advance(1)
    T.eq(fired, 0)
    T.eq(W.fire("PLAYER_MONEY"), 0)
end)
