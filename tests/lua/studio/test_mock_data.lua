-- groups: openui,library,framecraft
-- load: studio/lua/files.txt
-- The preview data source (docs/contracts.md section 5.2) and its mock character fixture.
local _, ns, T = ...
local MockData = ns.Studio.MockData
local Fixture = ns.Studio.MockCharacter

T.test("the fixture says it is a mock", function()
    T.ok(string.find(string.lower(Fixture.label), "mock", 1, true))
    T.ok(string.find(string.lower(MockData.new().label), "mock", 1, true))
end)

T.test("get returns plain values for the contract topics", function()
    local data = MockData.new()
    T.eq(data:get("money"), 1234567)
    T.eq(data:get("bags"), { used = 37, total = 68 })
    T.eq(data:get("item", 3858), { count = 23, name = "Mithril Ore" })
    T.eq(data:get("item", 7912), { count = 12, name = "Solid Stone" })
    T.eq(data:get("profession", "Mining"), { level = 187, max = 225 })
    T.eq(data:get("reputation", 72).standing, "Friendly")
end)

T.test("unknown things are nil, an item nobody holds counts zero without a name", function()
    local data = MockData.new()
    T.eq(data:get("item", 99999), { count = 0 })
    T.eq(data:get("item", "3858"), nil)
    T.eq(data:get("item", nil), nil)
    T.eq(data:get("profession", "Fishing"), nil)
    T.eq(data:get("reputation", 1), nil)
    T.eq(data:get("weather"), nil)
    T.eq(MockData.new({}):get("money"), nil)
    T.eq(MockData.new({}):get("bags"), nil)
end)

T.test("get hands out copies and the fixture is never modified", function()
    local data = MockData.new()
    local bags = data:get("bags")
    bags.used = 0
    data:get("item", 3858).count = 0
    T.eq(data:get("bags").used, 37)
    T.eq(data:get("item", 3858).count, 23)
    data:poke("money", nil, 5)
    data:poke("item", 3858, 1)
    data:poke("bags", nil, 1, 2)
    T.eq(Fixture.money, 1234567)
    T.eq(Fixture.items[3858].count, 23)
    T.eq(Fixture.bags, { used = 37, total = 68 })
end)

T.test("subscribe, poke and unsubscribe", function()
    local data = MockData.new()
    local money, ore, stone = 0, 0, 0
    local t1 = data:subscribe("money", nil, function() money = money + 1 end)
    local t2 = data:subscribe("item", 3858, function() ore = ore + 1 end)
    local t3 = data:subscribe("item", 7912, function() stone = stone + 1 end)
    T.ok(t1 ~= t2 and t2 ~= t3)
    T.eq(data:subscriptionCount(), 3)

    T.eq(data:poke("money", nil, 20000), true)
    T.eq(data:get("money"), 20000)
    T.eq({ money, ore, stone }, { 1, 0, 0 })

    T.eq(data:poke("item", 3858, 50), true)
    T.eq(data:get("item", 3858).count, 50)
    T.eq({ money, ore, stone }, { 1, 1, 0 })

    data:unsubscribe(t2)
    data:poke("item", 3858, 51)
    T.eq({ money, ore, stone }, { 1, 1, 0 })
    T.eq(data:subscriptionCount(), 2)
    data:unsubscribe(t2)
    data:unsubscribe(nil)
    T.eq(data:subscriptionCount(), 2)
end)

T.test("a poke that changes nothing does not notify", function()
    local data = MockData.new()
    local calls = 0
    data:subscribe("money", nil, function() calls = calls + 1 end)
    data:subscribe("bags", nil, function() calls = calls + 1 end)
    T.eq(data:poke("money", nil, 1234567), false)
    T.eq(data:poke("bags", nil, 37, 68), false)
    T.eq(data:poke("money", nil, "lots"), false)
    T.eq(data:poke("weather", nil, 1), false)
    T.eq(calls, 0)
end)

T.test("pokes are rounded and kept in range", function()
    local data = MockData.new()
    data:poke("money", nil, -5)
    T.eq(data:get("money"), 0)
    data:poke("money", nil, 10.6)
    T.eq(data:get("money"), 11)
    data:poke("bags", nil, 90, 40)
    T.eq(data:get("bags"), { used = 40, total = 40 })
    data:poke("bags", nil, 12)
    T.eq(data:get("bags"), { used = 12, total = 40 })
    data:poke("item", 4242, 3)
    T.eq(data:get("item", 4242), { count = 3 })
end)

T.test("a subscriber may unsubscribe another one during a notification", function()
    local data = MockData.new()
    local second = 0
    local t2
    data:subscribe("money", nil, function() data:unsubscribe(t2) end)
    t2 = data:subscribe("money", nil, function() second = second + 1 end)
    data:poke("money", nil, 1)
    T.eq(second, 0)
end)

T.test("item ids are numbers: a float with a whole value is the same item", function()
    -- Lua 5.3 and 5.4 (the browser VM) print 3858.0 for a float; lookups must not depend on that.
    local data = MockData.new()
    local float = 7716 / 2
    T.eq(data:get("item", float), { count = 23, name = "Mithril Ore" })
    local calls = 0
    data:subscribe("item", float, function() calls = calls + 1 end)
    data:subscribe("item", 3858, function() calls = calls + 1 end)
    T.eq(data:poke("item", 3858, 30), true)
    T.eq(calls, 2)
    T.eq(data:poke("item", float, 31), true)
    T.eq(calls, 4)
    T.eq(data:get("item", 3858).count, 31)
    T.eq(#data.itemOrder, 4, "a float id must not add a second entry")
end)

T.test("items by name: the sample's own items keep their counts, other names get a row", function()
    local mock = ns.Studio.MockData.new(ns.Studio.MockCharacter)
    local rows = mock:query("items", { names = { "mithril ore", "Heavy Mageweave Bandage" } }).rows
    T.eq({ rows[1].itemId, rows[1].name, rows[1].count }, { 3858, "Mithril Ore", 23 })
    T.eq({ rows[2].itemId, rows[2].name }, { 0, "Heavy Mageweave Bandage" })
    T.ok(rows[2].count >= 0 and rows[2].count < 25)
    T.eq(mock:query("items", { names = { "Heavy Mageweave Bandage" } }).rows[1].count, rows[2].count,
        "the same name always gives the same count")
end)

T.test("the sample paladin has the usual paladin buffs, each with a running timer", function()
    local mock = ns.Studio.MockData.new(ns.Studio.MockCharacter)
    local names = {}
    for _, row in ipairs(mock:query("auras", {}).rows) do
        names[#names + 1] = row.name
        T.ok(mock:timer(row.timer).status ~= "unknown", row.name)
    end
    local text = table.concat(names, ",")
    for _, wanted in ipairs({ "Wisdom", "Righteous Fury", "Seal of" }) do
        T.ok(string.find(text, wanted, 1, true), wanted)
    end
end)
