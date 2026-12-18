-- groups: openui,library,framecraft
-- load: tests/lua/addon/wow_stubs.lua, addon/FrameCraft/files.txt
-- Programs the real model wrote from the production prompt (18 Dec 2026, one per request),
-- drawn with the game-side data source against the stubbed client. Live data must never turn a
-- valid program into an invalid one: no diagnostics after the queries ran, every query ran.
local _, ns, T = ...
local W = WowStubs
local FC = ns.FrameCraft
local Addon = FC.Addon

local PROGRAMS = {
    { request = "Show my professions with their skill levels.",
      source = "root = Panel(\"Professions\", [heading, skills])\nheading = Text(\"Trade skills\", 15, \"gold\")\nskills = Column(@Each(profs.rows, \"p\", ProgressBar(p.name, p.level, p.max, p.kind == \"primary\" ? \"green\" : \"blue\", p.icon)))\nprofs = Query(\"professions\", {}, {rows: []})" },
    { request = "Gold and bag space at a glance.",
      source = "root = Panel(\"Gold and bags\", [gold, bagBar, bagHeading, bagList])\ngold = Text(\"Gold: \" + @Money(cash.copper), 16, \"gold\")\nbagBar = ProgressBar(\"Bag space\", bagInfo.used, bagInfo.total, bagInfo.free > 0 ? \"green\" : \"red\")\nbagHeading = Text(\"Bags\", 14, \"gray\")\nbagList = Column(@Each(bagInfo.rows, \"b\", ProgressBar(\"Bag \" + b.bag, b.used, b.total)), 4)\ncash = Query(\"money\", {}, {copper: 0})\nbagInfo = Query(\"bags\", {}, {used: 0, free: 0, total: 1, rows: []})" },
    { request = "Track how much Mithril Ore (3858) and Iron Ore (2772) I carry, goal 40 each.",
      source = "root = Panel(\"Ore goals\", [heading, oreList])\nheading = Text(\"Ore in bags\", 15, \"gold\")\noreList = Column(@Each(ores.rows, \"i\", ProgressBar(i.name, i.count, 40, i.count >= 40 ? \"green\" : \"blue\", i.icon)))\nores = Query(\"items\", {itemIds: [3858, 2772]}, {rows: []})" },
    { request = "My reputations, grouped, with progress bars.",
      source = "root = Panel(\"Reputations\", [title, watchedLine, listHead, repList], 340)\ntitle = Text(\"Reputations\", 16, \"gold\")\nwatchedLine = Text(reps.watched != null ? \"On the XP bar: \" + reps.watched : \"No faction tracked on the XP bar\", 11, \"gray\")\nlistHead = Text(@Count(reps.rows) + \" factions, grouped by heading\", 11, \"gray\")\nrepList = Column(@Each(sortedReps, \"r\", ProgressBar(r.group + \" - \" + r.name + \" (\" + r.standing + \")\", r.value, r.max, r.atWar ? \"red\" : \"blue\")))\nsortedReps = @Sort(reps.rows, \"group\", \"asc\")\nreps = Query(\"reputations\", {}, {watched: null, rows: []})" },
    { request = "A quest tracker: each quest with its objectives, completed ones in green.",
      source = "root = Panel(\"Quest tracker\", [summary, questList, emptyNote], 340)\nsummary = Row([countText, readyText])\ncountText = Text(log.count + \" quests in log\", 12, \"gold\")\nreadyText = Text(@Count(@Filter(log.rows, \"complete\", \"==\", true)) + \" ready to turn in\", 12, \"green\")\nquestList = Column(@Each(log.rows, \"q\", Column([Text(q.title, 13, q.complete ? \"green\" : \"gold\"), Text(\"Level \" + q.level + (q.zone != \"\" ? \" - \" + q.zone : \"\"), 10, \"gray\"), Column(@Each(q.objectives, \"o\", ProgressBar(o.text, o.have, o.need, o.done ? \"green\" : \"blue\")))], 4)), 10)\nemptyNote = Text(log.count == 0 ? \"No quests in your quest log.\" : \"\", 12, \"gray\")\nlog = Query(\"quests\", {}, {count: 0, rows: []})" },
    { request = "Gear durability: warn me when anything is below 30 percent.",
      source = "root = Panel(\"Gear durability\", [status, lowest, damagedHeading, damaged], 300)\nstatus = Text(@Count(@Filter(gear.rows, \"percent\", \"<\", 30)) > 0 ? @Count(@Filter(gear.rows, \"percent\", \"<\", 30)) + \" slot(s) below 30% durability\" : \"All gear is above 30% durability\", 14, @Count(@Filter(gear.rows, \"percent\", \"<\", 30)) > 0 ? \"red\" : \"green\")\nlowest = ProgressBar(\"Lowest durability\", gear.lowestPercent, 100, gear.lowestPercent < 30 ? \"red\" : gear.lowestPercent < 60 ? \"yellow\" : \"green\")\ndamagedHeading = Text(\"Below 30%\", 14, \"gold\")\ndamaged = Column(@Each(@Filter(gear.rows, \"percent\", \"<\", 30), \"r\", ProgressBar(r.slot, r.current, r.max, \"red\")))\ngear = Query(\"durability\", {}, {lowestPercent: 100, rows: []})" },
    { request = "Character sheet: level, experience to next level with rested, gold.",
      source = "root = Panel(\"Character sheet\", [header, xpBar, xpText, restedNote, goldText], 300)\nheader = Text(\"Level \" + me.level + \" \" + me.race + \" \" + me.class, 16, \"gold\")\nxpBar = ProgressBar(\"Experience to next level\", me.xp, me.xpMax, \"purple\")\nxpText = Text(@Percent(me.xp, me.xpMax) + \" of the way to level \" + (me.level + 1) + \"  (\" + me.xp + \" / \" + me.xpMax + \" xp)\", 12, \"gray\")\nrestedNote = Text(me.rested > 0 ? \"Rested: \" + me.rested + \" xp banked (+\" + @Percent(me.rested, me.xpMax) + \" of a level)\" : \"No rested experience banked\", 12, \"blue\")\ngoldText = Text(\"Gold: \" + @Money(money.copper), 14, \"gold\")\nme = Query(\"player\", {}, {name: \"\", level: 0, class: \"\", race: \"\", xp: 0, xpMax: 1, rested: 0, guild: null})\nmoney = Query(\"money\", {}, {copper: 0})" },
    { request = "Bag space per bag, plus how many free slots in total.",
      source = "root = Panel(\"Bag space\", [overview, freeLine, bagsHeading, bagList], 300)\noverview = ProgressBar(\"Bag space used\", bags.used, bags.total, \"blue\")\nfreeLine = Text(\"Free slots: \" + bags.free + \" of \" + bags.total, 12, bags.free > 0 ? \"green\" : \"red\")\nbagsHeading = Text(\"Per bag\", 14, \"gold\")\nbagList = Column(@Each(bags.rows, \"b\", ProgressBar(\"Bag \" + b.bag, b.used, b.total, b.used >= b.total ? \"red\" : \"green\")))\nbags = Query(\"bags\", {}, {used: 0, free: 0, total: 1, rows: []})" },
}

local function draw(source)
    W.reset()
    local errors = {}
    local report = function(where, err) errors[#errors + 1] = tostring(where) .. ": " .. tostring(err) end
    local toolkit = Addon.NativeToolkit.new({ onError = report })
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
        if widget.kind == "text" then out[#out + 1] = widget.fontString.text end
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
    local _, toolkit = draw(PROGRAMS[1].source)
    local shown = texts(toolkit)
    for _, name in ipairs({ "Blacksmithing", "Mining", "First Aid", "Cooking", "198 / 225" }) do
        T.ok(string.find(shown, name, 1, true), name .. " in " .. shown)
    end
    local _, toolkit8 = draw(PROGRAMS[8].source)
    shown = texts(toolkit8)
    T.ok(string.find(shown, "Backpack", 1, true) or string.find(shown, "Bag 0", 1, true), shown)
    local _, toolkit5 = draw(PROGRAMS[5].source)
    shown = texts(toolkit5)
    for _, text in ipairs({ "Down the Scarlet Path", "Scarlet Crusaders slain: 4/10", "4 / 10",
        "1 ready to turn in" }) do
        T.ok(string.find(shown, text, 1, true), text .. " in " .. shown)
    end
end)

T.test("a full quest log is cut to fit instead of blanking the panel", function()
    W.reset()
    local log = {}
    for q = 1, 40 do
        if q % 8 == 1 then log[#log + 1] = { title = "Zone " .. q, isHeader = true } end
        log[#log + 1] = { title = "Quest number " .. q, level = 30 + q % 10, questID = 1000 + q,
            complete = q % 5 == 0, objectives = {
                { text = "Things slain: 1/8", have = 1, need = 8 },
                { text = "Speak to someone", have = 0, need = 0 },
                { text = "Items found: 3/3", have = 3, need = 3 },
            } }
    end
    local errors = {}
    local report = function(where, err) errors[#errors + 1] = tostring(where) .. ": " .. tostring(err) end
    local toolkit = Addon.NativeToolkit.new({ onError = report })
    local data = Addon.NativeData.new({ onError = report })
    W.game.questLog = log
    local last
    local panel = FC.Renderer.new({ panelId = "p1", title = "t", toolkit = toolkit, data = data,
        store = {}, onDiagnostics = function(result) last = result end })
    panel:setSource(PROGRAMS[5].source)
    W.advance(0)
    T.eq(errors, {})
    T.eq(#last.errors, 1)
    T.eq(last.errors[1].code, "data-truncated")
    T.eq(last.errors[1].severity, "warning")
    T.eq(last.fatal, false)
    T.ok(last.nodeCount <= 256 and last.nodeCount > 50, "nodes: " .. last.nodeCount)
    -- A smaller log afterwards renders whole again.
    W.game.questLog = { log[1], log[2] }
    W.fire("QUEST_LOG_UPDATE")
    W.advance(0.5)
    T.eq(last.errors, {})
    panel:destroy()
    data:destroy()
end)

T.test("a quest step without a count is one step, done or not", function()
    W.reset()
    W.game.questLog = { { title = "Talk", level = 10, questID = 7, complete = false, objectives = {
        { text = "Speak to Raleigh", have = 0, need = 0, finished = false },
        { text = "Report back", have = 0, need = 0, finished = true } } } }
    local data = Addon.NativeData.new({ onError = function(_, err) error(err) end })
    local row = data:query("quests", {}).rows[1]
    T.eq(row.objectives, {
        { text = "Speak to Raleigh", have = 0, need = 1, done = false },
        { text = "Report back", have = 1, need = 1, done = true } })
    data:destroy()
end)
