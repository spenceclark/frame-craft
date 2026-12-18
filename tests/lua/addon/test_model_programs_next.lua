-- groups: openui,library,framecraft
-- load: tests/lua/addon/wow_stubs.lua, addon/FrameCraft/files.txt
-- Programs the real model wrote from the production prompt (18 Dec 2026, one per request) for the second and third query batches and the
-- library 2.3.0 components,
-- drawn with the game-side data source against the stubbed client. Live data must never turn a
-- valid program into an invalid one: no diagnostics after the queries ran, every query ran.
local _, ns, T = ...
local W = WowStubs
local FC = ns.FrameCraft
local Addon = FC.Addon

local PROGRAMS = {
    { request = "My axe skill and defense skill.",
      source = "root = Panel(\"Axe & Defense\", [defHeading, defense, defNote, axeHeading, axes, axeNote], 280)\ndefHeading = Text(\"Defense\", 15, \"gold\")\ndefense = Text(skills.defense == null ? \"Defense skill not shown\" : \"Defense \" + skills.defense, 12, \"white\")\ndefNote = Text(\"Defense includes gear bonus.\", null, \"gray\")\naxeHeading = Text(\"Axe skills\", 15, \"gold\")\naxes = Column(@Each(@Filter(skills.rows, \"name\", \"contains\", \"Axe\"), \"r\", ProgressBar(r.name, r.rank, r.max, \"green\")))\naxeNote = Text(\"Rank is without gear bonus.\", null, \"gray\")\nskills = Query(\"skills\", {}, {defense: null, rows: []})" },
    { request = "My gear with item levels, coloured by quality.",
      source = "root = Panel(\"Equipment\", [heading, gear, note], 320)\nheading = Text(\"Average item level \" + gearInfo.averageItemLevel, 15, \"gold\")\ngear = Column(@Each(gearInfo.rows, \"e\", Row([Text(e.slot + \": \" + e.name, 12, e.color, e.icon), Text(\"ilvl \" + e.itemLevel, 12, e.color)])))\nnote = Text(\"Colours show item quality.\", null, \"gray\")\ngearInfo = Query(\"equipment\", {}, {averageItemLevel: 0, rows: []})" },
    { request = "Party frames: each member with health and role.",
      source = "root = Panel(\"Party\", [heading, members], 300)\nheading = Text(grp.inGroup ? grp.count + \" in group\" : \"Not in a group\", 14, \"gold\")\nmembers = Column(@Each(grp.rows, \"m\", UnitBar(m.name + (m.dead ? \" - dead\" : \" - \" + m.role), m.unit, \"health\", m.dead ? \"red\" : (m.role == \"tank\" ? \"blue\" : (m.role == \"healer\" ? \"green\" : \"yellow\")))))\ngrp = Query(\"group\", {}, {inGroup: false, inRaid: false, count: 0, rows: []})" },
    { request = "My buffs with time left.",
      source = "root = Panel(\"My buffs\", [heading, summary, buffs], 300)\nheading = Text(\"Active buffs\", 15, \"gold\")\nsummary = Text(auras.count + \" active\", 11, \"gray\")\nbuffs = Column(@Each(auras.rows, \"a\", ProgressBar(a.timed ? a.name + \" - \" + @Duration(a.remainingSeconds) : a.name + \" (passive)\", a.remainingSeconds, a.durationSeconds > 0 ? a.durationSeconds : 1, a.timed ? (a.remainingSeconds <= 15 ? \"red\" : \"green\") : \"blue\", a.icon)))\nauras = Query(\"auras\", {unit: \"player\", kind: \"helpful\"}, {unit: \"player\", count: 0, rows: []})" },
    { request = "Cooldown tracker for Hammer of Justice, Lay on Hands and Divine Protection.",
      source = "root = Panel(\"Paladin cooldowns\", [heading, timers])\nheading = Text(@Count(@Filter(cd.rows, \"ready\", \"==\", true)) + \" of \" + @Count(cd.rows) + \" ready\", 14, \"gold\")\ntimers = Column(@Each(cd.rows, \"c\", Timer(c.name, c.timer, c.ready ? \"green\" : \"orange\", c.icon)))\ncd = Query(\"cooldowns\", {spells: [\"Hammer of Justice\", \"Lay on Hands\", \"Divine Protection\"]}, {rows: []})" },
    { request = "Raid lockouts and time until reset.",
      source = "root = Panel(\"Lockouts & resets\", [heading, summary, list, resets], 320)\nheading = Text(\"Saved instances\", 15, \"gold\")\nsummary = Text(@Count(locks.rows) + \" saved, \" + @Count(@Filter(locks.rows, \"raid\", \"==\", true)) + \" raids\", 12, \"gray\")\nlist = Column(@Each(@Sort(locks.rows, \"resetSeconds\", \"asc\"), \"l\", Column([Text(l.name + \" - \" + l.difficulty + (l.extended ? \" (extended)\" : \"\"), 13, l.raid ? \"orange\" : \"white\"), ProgressBar(l.bossesKilled + \" of \" + l.bossesTotal + \" bosses\", l.bossesKilled, l.bossesTotal > 0 ? l.bossesTotal : 1, l.bossesKilled >= l.bossesTotal ? \"green\" : \"red\"), Text(\"Resets in \" + @Duration(l.resetSeconds) + \" - \" + l.players + \" saved to it\", 12, \"gray\")], 2)))\nresets = Row([daily, weekly, serverTime])\ndaily = Text(\"Daily reset in \" + @Duration(clock.dailyResetSeconds), 12, \"blue\")\nweekly = Text(\"Weekly reset in \" + @Duration(clock.weeklyResetSeconds), 12, \"purple\")\nserverTime = Text(\"Server time \" + clock.serverTime, 12, \"gray\")\nlocks = Query(\"lockouts\", {}, {count: 0, rows: []})\nclock = Query(\"time\", {}, {serverTime: \"\", localTime: \"\", dailyResetSeconds: 0, weeklyResetSeconds: 0})" },
    { request = "Where am I: zone and coordinates, plus server time and daily reset.",
      source = "root = Panel(\"Where am I\", [place, coords, clock])\nplace = Column([zoneName, subZone], 2)\nzoneName = Text(loc.zone != \"\" ? loc.zone : \"Unknown zone\", 16, \"gold\")\nsubZone = Text(loc.subZone != \"\" ? loc.subZone : \"No sub-zone\", 12, \"gray\")\ncoords = Text(loc.hasPosition ? \"Coordinates: \" + loc.x + \", \" + loc.y : \"No map position in this place\", 12, \"white\")\nclock = Row([serverClock, resetDaily])\nserverClock = Text(\"Server time \" + timeInfo.serverTime, 12, \"white\")\nresetDaily = Text(\"Daily reset in \" + @Duration(timeInfo.dailyResetSeconds), 12, \"blue\")\nloc = Query(\"location\", {}, {zone: \"\", subZone: \"\", x: 0, y: 0, hasPosition: false, resting: false})\ntimeInfo = Query(\"time\", {}, {serverTime: \"\", localTime: \"\", dailyResetSeconds: 0, weeklyResetSeconds: 0})" },
    { request = "Character stats sheet with health and mana bars.",
      source = "root = Panel(\"Character sheet\", [header, vitals, attrHeading, coreRow1, coreRow2, armorLine, combatHeading, combatRow1, combatRow2], 300)\nheader = Text(me.name + \", level \" + me.level + \" \" + me.class, 15, \"gold\")\nvitals = Column([healthBar, manaBar], 6)\nhealthBar = UnitBar(\"Health\", \"player\", \"health\", \"green\")\nmanaBar = UnitBar(\"Mana\", \"player\", \"power\", \"blue\")\nattrHeading = Text(\"Attributes\", 14, \"gold\")\ncoreRow1 = Row([strText, agiText, staText])\nstrText = Text(\"Str \" + st.strength)\nagiText = Text(\"Agi \" + st.agility)\nstaText = Text(\"Sta \" + st.stamina)\ncoreRow2 = Row([intText, spiText, armorText])\nintText = Text(\"Int \" + st.intellect)\nspiText = Text(\"Spi \" + st.spirit)\narmorText = Text(\"Armor \" + st.armor)\narmorLine = Text(\"Attack power \" + st.attackPower, 12, \"gray\")\ncombatHeading = Text(\"Combat\", 14, \"gold\")\ncombatRow1 = Row([critText, spellCritText])\ncritText = Text(\"Crit \" + st.critChance + \"%\")\nspellCritText = Text(\"Spell crit \" + st.spellCritChance + \"%\")\ncombatRow2 = Row([dodgeText, defenseText])\ndodgeText = Text(\"Dodge \" + st.dodgeChance + \"%\")\ndefenseText = Text(\"Defense \" + sk.defense, 12, \"gray\")\nme = Query(\"player\", {}, {name: \"\", level: 0, class: \"\", race: \"\", xp: 0, xpMax: 1, rested: 0, guild: null})\nst = Query(\"stats\", {}, {strength: 0, agility: 0, stamina: 0, intellect: 0, spirit: 0, armor: 0, attackPower: 0, critChance: 0, spellCritChance: 0, dodgeChance: 0})\nsk = Query(\"skills\", {}, {defense: null, rows: []})" },
    { request = "Online guild members.",
      source = "root = Panel(\"Guild online\", [summary, members], 300)\nsummary = Text(guild.online + \" of \" + guild.total + \" guild members online\", 14, \"gold\")\nmembers = Column(@Each(@Filter(guild.rows, \"online\", \"==\", true), \"m\", Row([Text(m.name, 12, \"white\"), Text(\"Lv \" + m.level + \" \" + m.class, 12, \"gray\")])))\nguild = Query(\"friends\", {list: \"guild\"}, {list: \"\", online: 0, total: 0, rows: []})" },
    { request = "Honor and kills, plus my currencies.",
      source = "root = Panel(\"Honor and Currencies\", [pvpHead, honorBar, killsRow, currHead, currList], 320)\npvpHead = Text(\"PvP\", 15, \"gold\")\nhonorBar = ProgressBar(\"Honor\", pv.honor, pv.honorMax, \"purple\")\nkillsRow = Row([hk, sk])\nhk = Text(\"Honorable kills: \" + pv.honorableKills, 12, \"green\")\nsk = Text(\"This session: \" + pv.sessionKills, 12, \"gray\")\ncurrHead = Text(\"Currencies \" + @Count(curr.rows), 15, \"gold\")\ncurrList = Column(@Each(curr.rows, \"c\", ProgressBar(c.name, c.count, c.max, c.capped ? \"blue\" : \"gray\", c.icon)))\npv = Query(\"pvp\", {}, {honorableKills: 0, sessionKills: 0, honor: 0, honorMax: 1})\ncurr = Query(\"currencies\", {}, {rows: []})" },
    { request = "Hunter pet status and whether I have mail.",
      source = "root = Panel(\"Hunter & Mail\", [petSection, mailSection])\npetSection = Column([petHeading, petHealth, petXp], 4)\npetHeading = Text(pet.active ? pet.name + \" — Level \" + pet.level : \"No pet active\", 15, \"gold\")\npetHealth = UnitBar(\"Pet health\", \"pet\", \"health\")\npetXp = ProgressBar(\"Pet experience\", pet.xp, pet.xpMax > 0 ? pet.xpMax : 1, \"purple\")\nmailSection = Column([mailHeading, mailSummary, senders], 4)\nmailHeading = Text(\"Mailbox\", 15, \"gold\")\nmailSummary = Text(mail.hasNew ? \"New mail waiting\" : \"No new mail\", 12, mail.hasNew ? \"yellow\" : \"gray\")\nsenders = Column(@Each(mail.senders, \"s\", Text(\"From \" + s, 12, \"gray\")), 2)\npet = Query(\"pet\", {}, {active: false, name: \"\", level: 0, xp: 0, xpMax: 1})\nmail = Query(\"mail\", {}, {hasNew: false, senders: []})" },
    { request = "Show my bag contents as a grid of icons.",
      source = "root = Panel(\"Bag contents\", [heading, total, grid, note], 340)\nheading = Text(bagInfo.free + \" free slots across \" + @Count(bagInfo.rows) + \" bags\", 14, \"gold\")\ntotal = ProgressBar(\"Bag space used\", bagInfo.used, bagInfo.total, \"green\")\ngrid = Grid(@Each(@Sort(bagInfo.rows, \"used\", \"desc\"), \"b\", ProgressBar(b.name, b.used, b.total, b.used >= b.total ? \"orange\" : \"blue\")), 2, 6)\nnote = Text(\"The game does not give addons item-by-item bag contents, so each bar stands for one bag and its slots.\", null, \"gray\")\nbagInfo = Query(\"bags\", {}, {used: 0, free: 0, total: 1, rows: []})" },
    { request = "Character sheet with my portrait, and gear and stats on separate tabs.",
      source = "root = Panel(\"Character Sheet\", [tabs], 320)\ntabs = Tabs([\"Character\", \"Gear\", \"Stats\"], [charPage, gearPage, statsPage])\ncharPage = Column([top, xpBar, guildLine, whereLine, cashLine], 8)\ntop = Row([portrait, ident], 10)\nportrait = CharacterPortrait(\"player\", 64)\nident = Column([nameText, classText], 2)\nnameText = Text(me.name, 16, \"gold\")\nclassText = Text(\"Level \" + me.level + \" \" + me.race + \" \" + me.class, 12, \"gray\")\nxpBar = ProgressBar(\"Experience\", me.xp, me.xpMax, \"purple\")\nguildLine = Text(me.guild != null ? \"Guild: \" + me.guild : \"No guild\", 12)\nwhereLine = Text(loc.subZone != \"\" ? loc.zone + \" - \" + loc.subZone : loc.zone, 12, \"gray\")\ncashLine = Text(\"Gold: \" + @Money(cash.copper), 12, \"gold\")\ngearPage = Column([ilvlText, gearList, duraBar], 8)\nilvlText = Text(\"Average item level \" + gear.averageItemLevel, 14, \"gold\")\ngearList = Column(@Each(gear.rows, \"e\", Text(e.name + \"  iLvl \" + e.itemLevel, 12, e.color, e.icon)), 4)\nduraBar = ProgressBar(\"Lowest durability\", dur.lowestPercent, 100, dur.lowestPercent < 30 ? \"red\" : \"green\")\nstatsPage = Column([vitals, statGrid], 8)\nvitals = Column([healthBar, powerBar], 4)\nhealthBar = UnitBar(\"Health\", \"player\", \"health\")\npowerBar = UnitBar(\"Power\", \"player\", \"power\")\nstatGrid = Grid([strText, agiText, staText, intText, spiText, armorText, apText, critText, spellCritText, dodgeText], 2, 4)\nstrText = Text(\"Strength: \" + st.strength, 12)\nagiText = Text(\"Agility: \" + st.agility, 12)\nstaText = Text(\"Stamina: \" + st.stamina, 12)\nintText = Text(\"Intellect: \" + st.intellect, 12)\nspiText = Text(\"Spirit: \" + st.spirit, 12)\narmorText = Text(\"Armor: \" + st.armor, 12)\napText = Text(\"Attack power: \" + st.attackPower, 12)\ncritText = Text(\"Crit: \" + st.critChance + \"%\", 12)\nspellCritText = Text(\"Spell crit: \" + st.spellCritChance + \"%\", 12)\ndodgeText = Text(\"Dodge: \" + st.dodgeChance + \"%\", 12)\nme = Query(\"player\", {}, {name: \"\", level: 0, class: \"\", race: \"\", xp: 0, xpMax: 1, rested: 0, guild: null})\nloc = Query(\"location\", {}, {zone: \"\", subZone: \"\", x: 0, y: 0, hasPosition: false, resting: false})\ncash = Query(\"money\", {}, {copper: 0})\ngear = Query(\"equipment\", {}, {averageItemLevel: 0, rows: []})\ndur = Query(\"durability\", {}, {lowestPercent: 100, rows: []})\nst = Query(\"stats\", {}, {strength: 0, agility: 0, stamina: 0, intellect: 0, spirit: 0, armor: 0, attackPower: 0, critChance: 0, spellCritChance: 0, dodgeChance: 0})" },
    { request = "Mining tracker for Mithril Ore and Solid Stone where I can set the target amount with a slider.",
      source = "root = Panel(\"Mining tracker\", [intro, goalSlider, note, bars], 300)\nintro = Text(\"Mithril Ore and Solid Stone toward your target\", 12, \"gray\")\ngoalSlider = Slider(\"Target amount\", $goal, 5, 300, 5)\nnote = Text(@Count(@Filter(ore.rows, \"count\", \">=\", $goal)) + \" of \" + @Count(ore.rows) + \" at target\", 12, \"gold\")\nbars = Column(@Each(ore.rows, \"i\", ProgressBar(i.name, i.count, $goal, i.count >= $goal ? \"green\" : \"blue\", i.icon)))\nore = Query(\"items\", {itemIds: [3858, 7912]}, {rows: []})\n$goal = 50" },
    { request = "My gear as a grid of icons.",
      source = "root = Panel(\"My gear\", [heading, gear])\nheading = Text(\"Equipped gear — average item level \" + equip.averageItemLevel, 14, \"gold\")\ngear = Grid(@Each(equip.rows, \"e\", Icon(e.icon, 32, e.slot)), 4, 8)\nequip = Query(\"equipment\", {}, {averageItemLevel: 0, rows: []})" },
    { request = "Bag counts for heavy mageweave bandage, superior healing potion and ice cold milk.",
      source = "root = Panel(\"Bag counts\", [heading, counts])\nheading = Text(\"Reagents on hand\", 14, \"gold\")\ncounts = Column(@Each(carried.rows, \"i\", Text(i.name + \" x\" + i.count, 12, i.count > 0 ? \"green\" : \"gray\", i.icon)))\ncarried = Query(\"items\", {names: [\"Heavy Mageweave Bandage\", \"Superior Healing Potion\", \"Ice Cold Milk\"]}, {rows: []})" },
    { request = "My active buffs.",
      source = "root = Panel(\"Active buffs\", [heading, buffs])\nheading = Text(@Count(buffList.rows) + \" active\", 14, \"gold\")\nbuffs = Column(@Each(buffList.rows, \"a\", Timer(a.name, a.timer, \"green\", a.icon)))\nbuffList = Query(\"auras\", {unit: \"player\", kind: \"helpful\"}, {unit: \"player\", count: 0, rows: []})" },
}

local function draw(source)
    W.reset()
    local errors = {}
    local report = function(where, err) errors[#errors + 1] = tostring(where) .. ": " .. tostring(err) end
    local toolkit = Addon.NativeToolkit.new({ onError = report, readTimer = Addon.Timers.read,
        readUnit = Addon.Timers.readUnit })
    local data = Addon.NativeData.new({ onError = report })
    local last
    local panel = FC.Renderer.new({
        panelId = "p1", title = "t", toolkit = toolkit, data = data, store = {},
        onError = function(message) errors[#errors + 1] = "renderer: " .. tostring(message) end,
        onDiagnostics = function(result) last = result end,
    })
    panel:setSource(source)
    W.advance(0)
    return panel, toolkit, data, errors, last
end

local function texts(toolkit)
    local out = {}
    for widget in pairs(toolkit:getRoot("p1").widgets) do
        local kind = widget.kind
        if kind == "text" or kind == "unitbar" or kind == "timer" or kind == "bar" then
            out[#out + 1] = widget.fontString.text
        end
    end
    table.sort(out)
    return table.concat(out, " | ")
end

for i = 1, #PROGRAMS do
    local case = PROGRAMS[i]
    T.test("model program " .. i .. ": " .. case.request, function()
        local panel, toolkit, data, errors, result = draw(case.source)
        T.eq(errors, {})
        T.eq(result.errors, {}, texts(toolkit))
        T.eq(FC.isDeployable(result), true)
        T.ok(#result.queries > 0)
        for j = 1, #result.queries do
            T.ok(panel.queries[result.queries[j].statementId].last ~= nil,
                result.queries[j].tool .. " returned data")
        end
        T.ok(toolkit.liveWidgets > 2)
        panel:destroy()
        data:destroy()
    end)
end

T.test("the generated programs show the stubbed character", function()
    local function shown(i)
        local _, toolkit = draw(PROGRAMS[i].source)
        return texts(toolkit)
    end
    local checks = {
        [1] = { "Defense 229", "Axe skills" },
        [3] = { "Ja-Ki", "80 / 100" },
        [4] = { "Blessing of Might" },
        [5] = { "Hammer of Justice" },
        [6] = { "Scarlet Monastery", "2 / 4" },
        [7] = { "Stormwind City", "61.2" },
        [9] = { "Amy" },
        [10] = { "Honor Points", "1,420 / 25,000" },
        [11] = { "No pet active", "From Ja-Ki" },
        [8] = { "3,420 / 4,211", "1,742 / 1,742" },
        [13] = { "Character", "Gear", "Stats", "Stubadin" },
        [14] = { "Target amount: 50", "at target" },
        [15] = { "average item level 42", "Head", "Main hand" },
        [16] = { "Heavy Mageweave Bandage x7", "Superior Healing Potion x0" },
        [17] = { "Blessing of Might", "2m 05s", "Devotion Aura" },
    }
    for i, wanted in pairs(checks) do
        local text = shown(i)
        for _, w in ipairs(wanted) do T.ok(string.find(text, w, 1, true), w .. " in " .. text) end
    end
end)

T.test("dragging the generated slider moves every bar's target", function()
    local panel, toolkit, data, errors = draw(PROGRAMS[14].source)
    local slider
    for widget in pairs(toolkit:getRoot("p1").widgets) do
        if widget.kind == "slider" then slider = widget end
    end
    T.ok(slider ~= nil)
    local before = texts(toolkit)
    W.slide(slider.slider, 5)
    W.advance(0)
    local after = texts(toolkit)
    T.ok(string.find(after, "Target amount: 5 ", 1, true) or string.find(after, "Target amount: 5|", 1, true)
        or string.find(after, "Target amount: 5$"), after)
    T.ok(before ~= after)
    T.eq(errors, {})
    panel:destroy()
    data:destroy()
end)

T.test("buffs as icons in a row count down on the icons", function()
    local _, toolkit, _, errors, result = draw([[
root = Panel("Buffs", [heading, buffRow])
heading = Text("Active buffs", 14, "gold")
buffRow = Row([mightGroup, auraGroup])
mightGroup = Column(@Each(mightRows, "a", Icon(a.icon, 32, a.name, a.timer)))
auraGroup = Column(@Each(auraRows, "a", Icon(a.icon, 32, a.name, a.timer)))
mightRows = @Filter(au.rows, "name", "contains", "Might")
auraRows = @Filter(au.rows, "name", "contains", "Devotion")
au = Query("auras", {unit: "player", kind: "helpful"}, {unit: "player", count: 0, rows: []})
]])
    T.eq(errors, {})
    T.eq(result.errors, {})
    local running, plain = 0, 0
    for widget in pairs(toolkit:getRoot("p1").widgets) do
        if widget.kind == "icon" then
            if widget.cooldown.cooldown then running = running + 1 else plain = plain + 1 end
        end
    end
    T.eq({ running, plain }, { 1, 1 }, "Blessing of Might counts down; Devotion Aura has no duration")
end)
