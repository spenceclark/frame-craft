-- groups: openui,library,framecraft
-- load: tests/lua/addon/wow_stubs.lua, addon/FrameCraft/files.txt
-- The second batch of game queries against the stubbed client: equipment, currencies, auras,
-- cooldowns, group, lockouts, location and time. Shapes follow the Forever probe (Dec 2026).
local _, ns, T = ...
local W = WowStubs
local Addon = ns.FrameCraft.Addon

local function data()
    W.reset()
    local errors = {}
    local source = Addon.NativeData.new({ onError = function(where, err)
        errors[#errors + 1] = tostring(where) .. ": " .. tostring(err)
    end })
    return source, errors
end

T.test("equipment lists worn items with quality, colour and item level", function()
    local d, errors = data()
    local result = d:query("equipment", {})
    T.eq(errors, {})
    T.eq(result.averageItemLevel, 42)
    T.eq(#result.rows, 3)
    T.eq(result.rows[1], { slot = "Head", slotId = 1, itemId = 10000, name = "Crested Heater Shield",
        icon = 133071, quality = "Common", color = "#ffffff", itemLevel = 1 })
    T.eq(result.rows[3].name, "Item 10002", "not cached yet")
    T.eq(result.rows[3].icon, 133476)
end)

T.test("currencies follow the currency tab with groups and a usable maximum", function()
    local d = data()
    T.eq(d:query("currencies", {}).rows, {
        { currencyId = 1792, name = "Honor Points", group = "Player vs. Player", icon = 2173919,
            count = 1420, capped = true, max = 25000 },
        { currencyId = 3402, name = "Merchant's Favor", group = "Professions & Tradeskills",
            icon = 135725, count = 7, capped = false, max = 7 },
    })
end)

T.test("auras count down and hidden names never leave a row without text", function()
    local d = data()
    local helpful = d:query("auras", {})
    T.eq(helpful.unit, "player")
    T.eq(helpful.count, 2)
    T.eq(helpful.rows[1], { name = "Blessing of Might", hidden = false, icon = 135906, spellId = 19838,
        stacks = 0, timed = true, remainingSeconds = 125, durationSeconds = 300,
        timer = "aura:player:19838" })
    T.eq({ helpful.rows[2].timed, helpful.rows[2].remainingSeconds }, { false, 0 })
    W.advance(5)
    T.eq(d:query("auras", { unit = "player" }).rows[1].remainingSeconds, 120)
    local harmful = d:query("auras", { unit = "player", kind = "harmful" })
    T.eq({ harmful.rows[1].name, harmful.rows[1].stacks }, { "Weakened Soul", 2 })
    W.game.auras.player.HELPFUL[1].name = function() return W.secret() end
    local hidden = d:query("auras", {}).rows[1]
    T.eq({ hidden.name, hidden.hidden }, { "Blessing of Might", false }, "a name seen before is kept")
    table.insert(W.game.auras.player.HELPFUL, { name = function() return W.secret() end, id = 7294,
        icon = 135873 })
    local unseen = d:query("auras", {}).rows[3]
    T.eq({ unseen.name, unseen.hidden }, { "Aura", true })
    T.eq(d:query("auras", { unit = "nameplate1" }).unit, "player", "only the listed units")
    T.eq(d:query("auras", { unit = "target" }).rows, {})
end)

T.test("cooldowns report ready from the game's flags and a timer key, never a time", function()
    local d = data()
    local rows = d:query("cooldowns", { spells = { "Hammer of Justice", "Lay on Hands", "Holy Light",
        "Fireball" } }).rows
    T.eq(rows[1], { name = "Hammer of Justice", known = true, hidden = false, ready = false,
        timer = "cooldown:853", icon = 135963, spellId = 853 })
    T.eq({ rows[2].ready, rows[2].timer }, { false, "cooldown:633" })
    T.eq(rows[3].ready, true, "the global cooldown is not a cooldown")
    T.eq(rows[4], { name = "Fireball", known = false, hidden = false, ready = false, timer = "" })
    W.advance(60)
    T.eq(d:query("cooldowns", { spells = { "Hammer of Justice" } }).rows[1].ready, true)
end)

T.test("in combat the times are secret but ready still follows isActive and isOnGCD", function()
    local d, errors = data()
    W.combat = true
    local rows = d:query("cooldowns", { spells = { "Hammer of Justice", "Holy Light" } }).rows
    T.eq(errors, {})
    T.eq({ rows[1].ready, rows[1].hidden, rows[1].timer }, { false, false, "cooldown:853" })
    T.eq({ rows[2].ready, rows[2].hidden }, { true, false }, "on the global cooldown is ready")
    W.advance(61)
    T.eq(d:query("cooldowns", { spells = { "Hammer of Justice" } }).rows[1].ready, true)
    -- Only when even the flags are hidden is the row unknown: neither ready nor not.
    W.game.spells["Hammer of Justice"].flagsHidden = true
    local row = d:query("cooldowns", { spells = { "Hammer of Justice" } }).rows[1]
    T.eq({ row.known, row.hidden, row.ready }, { true, true, false })
end)

T.test("group lists the player and party with unit, role and state, never a health number", function()
    local d = data()
    local result = d:query("group", {})
    T.eq({ result.inGroup, result.inRaid, result.count }, { true, false, 3 })
    T.eq(result.rows[1].unit, "player")
    T.eq(result.rows[2], { name = "Ja-Ki", unit = "party1", class = "Rogue", level = 39,
        online = true, dead = false, role = "damage" })
    T.eq({ result.rows[3].dead, result.rows[3].role }, { true, "tank" })
    W.game.group.party = {}
    T.eq(d:query("group", {}).count, 1)
    T.eq(d:query("group", {}).inGroup, false)
end)

T.test("lockouts ask the server once and list saved instances", function()
    local d = data()
    T.eq(d:query("lockouts", {}).rows, { { name = "Scarlet Monastery", difficulty = "Normal",
        raid = false, players = 5, locked = true, extended = false, resetSeconds = 50000,
        bossesKilled = 2, bossesTotal = 4 } })
    d:query("lockouts", {})
    T.ok((W.game.raidInfoRequests or 0) <= 1, "no request loop")
end)

T.test("location and time", function()
    local d = data()
    T.eq(d:query("location", {}), { zone = "Stormwind City", subZone = "Trade District", x = 61.2,
        y = 74.6, hasPosition = true, resting = true })
    W.game.location.x = nil
    T.eq(d:query("location", {}).hasPosition, false)
    local time = d:query("time", {})
    T.eq({ time.serverTime, time.dailyResetSeconds, time.weeklyResetSeconds }, { "21:07", 34083, 379683 })
    T.eq(type(time.localTime), "string")
end)

T.test("timed queries refresh on their own and an unknown event is skipped quietly", function()
    local d, errors = data()
    local runs = 0
    local token = d:watch("auras", {}, function() runs = runs + 1 end)
    for _ = 1, 4 do W.advance(1) end
    T.ok(runs >= 3, "runs: " .. runs)
    d:unsubscribe(token)
    C_EventUtils = { IsEventValid = function(event) return event ~= "UNIT_CONNECTION" end }
    local saved = W.knownEvents.UNIT_CONNECTION
    W.knownEvents.UNIT_CONNECTION = nil
    d:watch("group", {}, function() end)
    T.eq(errors, {})
    W.knownEvents.UNIT_CONNECTION = saved
    C_EventUtils = nil
    d:destroy()
end)

T.test("stats read the character sheet with whole numbers and two-decimal chances", function()
    local d = data()
    T.eq(d:query("stats", {}), { strength = 120, agility = 60, stamina = 140, intellect = 70,
        spirit = 80, armor = 1934, attackPower = 240, critChance = 5.12, spellCritChance = 3.5,
        dodgeChance = 4.25 })
end)

T.test("hidden stats make the whole result unknown, never a wrong 0", function()
    local d = data()
    W.game.stats[1] = function() return W.secret() end
    T.eq(d:query("stats", {}), nil, "nil keeps the panel's last result")
end)

T.test("a raid lists every raid member", function()
    local d = data()
    W.game.group.raid = true
    local result = d:query("group", {})
    T.eq({ result.inGroup, result.inRaid, result.count }, { true, true, 3 })
    T.eq({ result.rows[1].name, result.rows[2].name, result.rows[3].name },
        { "Stubadin", "Ja-Ki", "Bamse-Maxer" })
end)

T.test("pvp reads kills and the honor currency", function()
    local d = data()
    T.eq(d:query("pvp", {}), { honorableKills = 31, sessionKills = 2, honor = 1420, honorMax = 25000 })
end)

T.test("friends and guild list online people first and ask for the roster sparingly", function()
    local d = data()
    T.eq(d:query("friends", {}), { list = "friends", online = 1, total = 1, rows = {
        { name = "Ja-Ki", level = 39, class = "Rogue", zone = "Feralas", online = true, rank = "" } } })
    local guild = d:query("friends", { list = "guild" })
    T.eq({ guild.list, guild.online, guild.total }, { "guild", 1, 2 })
    T.eq(guild.rows[1].name, "Amy")
    T.eq(guild.rows[1].rank, "Officer")
    d:query("friends", { list = "guild" })
    T.eq(W.game.rosterRequests, 1)
end)

T.test("pet is inactive without a pet and reads level and experience with one", function()
    local d = data()
    T.eq(d:query("pet", {}), { active = false, name = "", level = 0, xp = 0, xpMax = 1 })
    W.game.pet = { name = "Wolf", level = 38, xp = 300, xpMax = 900, health = 50, healthMax = 200 }
    T.eq(d:query("pet", {}), { active = true, name = "Wolf", level = 38, xp = 300, xpMax = 900 })
end)

T.test("mail says whether new mail waits and from whom", function()
    local d = data()
    T.eq(d:query("mail", {}), { hasNew = true, senders = { "Ja-Ki", "Auction House" } })
    W.game.mail = { new = false, senders = {} }
    T.eq(d:query("mail", {}), { hasNew = false, senders = {} })
end)

T.test("items by name: found in the bags whatever the case, the id never guessed", function()
    local d = data()
    local rows = d:query("items", { names = { "heavy mageweave bandage", "Mithril Ore", "Solid Stone", "Runecloth" } }).rows
    T.eq(rows[1], { itemId = 8545, name = "Heavy Mageweave Bandage", icon = 133690, count = 7 })
    T.eq({ rows[2].itemId, rows[2].count }, { 3858, 12 })
    T.eq(rows[3], { itemId = 0, name = "Solid Stone", count = 0 }, "not carried, not cached: as asked")
    T.eq(rows[4], { itemId = 0, name = "Runecloth", count = 0 })
    local both = d:query("items", { itemIds = { 3858 }, names = { "Heavy Mageweave Bandage" } }).rows
    T.eq({ both[1].itemId, both[2].itemId }, { 3858, 8545 })
    T.eq(d:query("items", {}).rows, {})
end)
