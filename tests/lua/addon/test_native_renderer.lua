-- groups: openui,library,framecraft
-- load: tests/lua/addon/wow_stubs.lua, addon/FrameCraft/files.txt
-- The shared renderer core driving the native toolkit and data source: the consumer side of
-- docs/contracts.md sections 5.1 and 5.2. The view tests use hand-built trees, so they hold
-- whatever state the OpenUI parser is in; the last tests go through Main.lua end to end.
local _, ns, T = ...
local W = WowStubs
local FC = ns.FrameCraft
local Addon = FC.Addon

local function node(kind, path, props, statementId)
    return { type = kind, path = path, props = props or {}, statementId = statementId }
end

local function gathering(withStone)
    local materials = {
        node("Text", "root/c3/c1", { content = "Materials", size = 16, color = "gold" }, "heading"),
        node("ProgressBar", "root/c3/c2", { label = "Mithril Ore", value = 12, maximum = 50, icon = 134579 }, "ore"),
    }
    if withStone then
        materials[#materials + 1] = node("ProgressBar", "root/c3/c3", { label = "Solid Stone", value = 0, maximum = 20 }, "stone")
    end
    return node("Panel", "root", {
        title = "Gathering dashboard",
        width = 320,
        children = {
            node("Row", "root/c1", { children = {
                node("Text", "root/c1/c1", { content = "Gold: 123g 45s 67c", color = "gold" }, "gold"),
                node("ProgressBar", "root/c1/c2", { label = "Bags", value = 20, maximum = 30 }, "bags"),
            } }, "overview"),
            node("Column", "root/c3", { children = materials }, "materials"),
            node("ProgressBar", "root/c5", { label = "Rep grind", value = 30, maximum = 120 }, "grind"),
            node("Checklist", "root/c4", {
                title = "Tonight", items = { "Visit trainer", "Gather materials", "Check mail" },
            }, "goals"),
        },
    }, "root")
end

local views = {}

local function setup(store)
    for i = 1, #views do views[i].view:destroy() views[i].data:destroy() end
    views = {}
    W.reset()
    local errors = {}
    local report = function(where, err) errors[#errors + 1] = tostring(where) .. ": " .. tostring(err) end
    local toolkit = Addon.NativeToolkit.new({ onError = report })
    local data = Addon.NativeData.new({ onError = report })
    local view = FC.View.new({
        toolkit = toolkit, data = data, store = store or {}, panelId = "p1", title = "Fallback",
        onError = function(message) errors[#errors + 1] = "view: " .. tostring(message) end,
    })
    views[1] = { view = view, data = data }
    return view, toolkit, data, errors
end

-- Widget keys are opaque to a toolkit, so the tests find widgets by what they show.
local function widgetsByKey(toolkit)
    local byKey = {}
    for widget in pairs(toolkit:getRoot("p1").widgets) do byKey[widget.key] = widget end
    return byKey
end

local function textWidget(toolkit, text)
    local found
    for widget in pairs(toolkit:getRoot("p1").widgets) do
        if widget.kind == "text" and widget.fontString.text == text then
            if found then error("two text widgets show '" .. text .. "'") end
            found = widget
        end
    end
    return found
end

local function hasText(toolkit, text)
    for widget in pairs(toolkit:getRoot("p1").widgets) do
        if widget.kind == "text" and widget.fontString.text == text then return true end
    end
    return false
end

local function checkWidget(toolkit, label)
    for widget in pairs(toolkit:getRoot("p1").widgets) do
        if widget.kind == "check" and widget.fontString.text == label then return widget end
    end
    return nil
end

-- The bar drawn directly under the text widget showing `countText` (label, count, bar meters).
local function barUnder(toolkit, countText)
    local count = textWidget(toolkit, countText)
    if not count then return nil end
    local best, bestGap
    for widget in pairs(toolkit:getRoot("p1").widgets) do
        if widget.kind == "bar" then
            local gap = -widget.frame.points[1].y - (-count.frame.points[1].y)
            local right = widget.frame.points[1].x + widget.frame.width
            local inColumn = count.frame.points[1].x >= widget.frame.points[1].x - 0.01
                and count.frame.points[1].x + count.frame.width <= right + 0.01
            if gap > 0 and inColumn and (not bestGap or gap < bestGap) then best, bestGap = widget, gap end
        end
    end
    return best
end

T.test("the view draws the gathering dashboard through the native toolkit", function()
    local view, toolkit, _, errors = setup()
    view:setTree(gathering(true), true)
    T.eq(toolkit:getRoot("p1"), nil, "nothing is drawn before the next frame")
    W.advance(0)
    T.eq(errors, {})
    local root = toolkit:getRoot("p1")
    T.ok(root and W.isVisible(root.frame))
    T.eq(root.titleText.text, "Gathering dashboard")
    T.eq(root.content.width, 320)
    T.ok(root.content.height > 100)
    T.eq(root.frame.height, root.content.height + Addon.NativeToolkit.THEME.titleHeight)

    for _, text in ipairs({ "Gold: 123g 45s 67c", "Bags", "20 / 30", "Materials", "Mithril Ore",
        "12 / 50", "Solid Stone", "0 / 20", "Rep grind", "30 / 120", "Tonight" }) do
        T.ok(hasText(toolkit, text), "shows '" .. text .. "'")
    end
    T.eq(textWidget(toolkit, "20 / 30").fontString.justifyH, "RIGHT")
    local icons = 0
    for widget in pairs(toolkit:getRoot("p1").widgets) do
        if widget.kind == "icon" then
            icons = icons + 1
            T.eq(widget.texture.texture, 134579, "a game file id reaches the texture")
        end
    end
    T.eq(icons, 1)
    T.eq(textWidget(toolkit, "Materials").fontString.fontSize, 16)
    T.eq(textWidget(toolkit, "Materials").fontString.textColor, { 1, 0.82, 0, 1 },
        "named colour reaches the font string")
    local bagBar, oreBar, grindBar = barUnder(toolkit, "20 / 30"), barUnder(toolkit, "12 / 50"),
        barUnder(toolkit, "30 / 120")
    T.eq({ bagBar.frame.value, bagBar.frame.max }, { 20, 30 })
    T.eq({ oreBar.frame.value, oreBar.frame.max }, { 12, 50 })
    T.eq({ grindBar.frame.value, grindBar.frame.max }, { 30, 120 })
    for _, label in ipairs({ "Visit trainer", "Gather materials", "Check mail" }) do
        local check = checkWidget(toolkit, label)
        T.ok(check, "tick box '" .. label .. "'")
        T.eq(check.button.checked, false)
    end

    local w = widgetsByKey(toolkit)
    -- every widget sits inside the content area the layout asked for
    for key, widget in pairs(w) do
        local frame = widget.frame
        local p = frame.points[1]
        T.eq(#frame.points, 1, key)
        T.ok(p.relativeTo == root.content, key)
        T.ok(p.x >= 0 and -p.y >= 0, key .. " starts inside")
        T.ok(p.x + frame.width <= root.content.width + 0.01, key .. " fits the width")
        T.ok(-p.y + frame.height <= root.content.height + 0.01, key .. " fits the height")
        T.ok(W.isVisible(frame), key .. " is visible")
    end
end)

-- live data through the renderer ---------------------------------------------------------

local GATHERING = table.concat({
    'root = Panel("Gathering dashboard", [overview, materials], 320)',
    'overview = Row([gold, bagSpace])',
    'gold = Text("Gold: " + @Money(money.copper), 12, "gold")',
    'bagSpace = ProgressBar("Bags", bags.used, bags.total)',
    'materials = Column([heading, tracked])',
    'heading = Text("Materials", 16)',
    'tracked = Column(@Each(items.rows, "i", ProgressBar(i.name, i.count, 50, null, i.icon)))',
    'money = Query("money", {}, {copper: 0})',
    'bags = Query("bags", {}, {used: 0, free: 0, total: 1, rows: []})',
    'items = Query("items", {itemIds: [3858, 7912]}, {rows: []})',
    '',
}, "\n")

local renderers = {}

local function live(source, store)
    for i = 1, #renderers do renderers[i].panel:destroy() renderers[i].data:destroy() end
    renderers = {}
    W.reset()
    local errors = {}
    local report = function(where, err) errors[#errors + 1] = tostring(where) .. ": " .. tostring(err) end
    local toolkit = Addon.NativeToolkit.new({ onError = report })
    local data = Addon.NativeData.new({ onError = report })
    local diagnostics
    local panel = FC.Renderer.new({
        panelId = "p1", title = "Fallback", toolkit = toolkit, data = data, store = store or {},
        onError = function(message) errors[#errors + 1] = "view: " .. tostring(message) end,
        onDiagnostics = function(result) diagnostics = result end,
    })
    renderers[1] = { panel = panel, data = data }
    panel:setSource(source)
    W.advance(0)
    return panel, toolkit, data, errors, function() return diagnostics end
end

T.test("queries fill the panel from the game when the program is complete", function()
    local _, toolkit, _, errors, diagnostics = live(GATHERING)
    T.eq(errors, {})
    T.eq(diagnostics().errors, {})
    for _, text in ipairs({ "Gold: 123g 45s 67c", "Bags", "20 / 30", "Mithril Ore", "12 / 50",
        "Item 7912", "0 / 50" }) do
        T.ok(hasText(toolkit, text), "shows '" .. text .. "'")
    end
end)

T.test("gold, bag and item changes update the same widgets in place", function()
    local _, toolkit, data, errors = live(GATHERING)
    local before = widgetsByKey(toolkit)
    local framesBefore, regionsBefore = #W.frames, #W.regions

    W.game.money = 987654321
    W.game.bags[0].free = 2
    W.game.items[3858].count = 50
    W.game.items[7912].cached = true
    W.game.items[7912].count = 3
    W.fire("PLAYER_MONEY")
    W.fire("BAG_UPDATE_DELAYED")
    W.fire("GET_ITEM_INFO_RECEIVED", 7912, true)
    T.ok(hasText(toolkit, "Gold: 123g 45s 67c"), "not before the debounce")
    W.advance(0.5)
    T.eq(errors, {})
    T.eq(data.notifications, 1, "one debounced pass for the whole burst")

    local after = widgetsByKey(toolkit)
    for key, widget in pairs(before) do
        T.ok(after[key] == widget, key .. " is the same widget")
    end
    T.eq(#W.frames, framesBefore, "no frame was created")
    T.eq(#W.regions, regionsBefore, "no texture or font string was created")
    for _, text in ipairs({ "Gold: 98,765g 43s 21c", "28 / 30", "50 / 50", "Solid Stone", "3 / 50" }) do
        T.ok(hasText(toolkit, text), "now shows '" .. text .. "'")
    end
    T.ok(not hasText(toolkit, "Item 7912"))
    T.eq(barUnder(toolkit, "28 / 30").frame.value, 28)
end)

T.test("secret or missing game values never reach a widget; the defaults stay", function()
    W.reset()
    local _, toolkit, _, errors, diagnostics = live(GATHERING)
    W.game.money = W.secret()
    W.game.bags[1].free = W.secret()
    W.game.items[3858].count = W.secret()
    W.fire("PLAYER_MONEY")
    W.fire("BAG_UPDATE_DELAYED")
    W.advance(0.5)
    T.eq(errors, {})
    T.eq(diagnostics().errors, {})
    T.ok(hasText(toolkit, "Gold: 123g 45s 67c"), "an unknown result keeps the last one")
    T.ok(hasText(toolkit, "0 / 50"), "a hidden count reads 0, the item stays listed")
    for widget in pairs(toolkit:getRoot("p1").widgets) do
        if widget.kind == "text" then T.ok(not W.isSecret(widget.fontString.text)) end
    end
end)

T.test("a refresh interval runs the query on a timer of at least a second", function()
    local panel, _, _, errors = live(table.concat({
        'root = Panel("Money", [gold])',
        'gold = Text("Gold: " + @Money(money.copper))',
        'money = Query("money", {}, {copper: 0}, 0.1)',
    }, "\n"))
    T.eq(W.liveTickers(), 1)
    W.game.money = 5
    W.advance(0.5)
    T.ok(not hasText(Addon.NativeToolkit and renderers[1].panel.toolkit, "Gold: 5c"), "not before a second")
    W.advance(0.6)
    T.ok(hasText(renderers[1].panel.toolkit, "Gold: 5c"))
    T.eq(errors, {})
    panel:destroy()
    T.eq(W.liveTickers(), 0)
end)

T.test("every query of the catalog reads the stubbed client without errors", function()
    W.reset()
    local data = Addon.NativeData.new({ onError = function(where, err) error(where .. ": " .. tostring(err)) end })
    local player = data:query("player", {})
    T.eq(player, { name = "Stubadin", level = 45, class = "Paladin", race = "Dwarf", xp = 40886,
        xpMax = 117500, rested = 4890 })
    T.eq(data:query("money", {}), { copper = 1234567 })
    T.eq(data:query("bags", {}), { used = 20, free = 10, total = 30, rows = {
        { bag = 0, name = "Backpack", used = 6, total = 16 },
        { bag = 1, name = "Linen Bag", used = 14, total = 14 } } })
    T.eq(data:query("items", { itemIds = { 3858, 7912 } }).rows, {
        { itemId = 3858, name = "Mithril Ore", icon = 134579, count = 12 },
        { itemId = 7912, name = "Item 7912", icon = 135240, count = 0 },
    })
    T.eq(data:query("professions", {}).rows, {
        { name = "Blacksmithing", icon = 136241, level = 198, bonus = 0, max = 225, kind = "primary" },
        { name = "Mining", icon = 136248, level = 227, bonus = 4, max = 300, kind = "primary" },
        { name = "First Aid", icon = 135966, level = 270, bonus = 0, max = 300, kind = "secondary" },
        { name = "Cooking", icon = 133971, level = 6, bonus = 0, max = 75, kind = "secondary" },
    })
    local reps = data:query("reputations", {})
    T.eq(reps.watched, "Stormwind")
    T.eq(reps.rows[1], { factionId = 69, name = "Darnassus", group = "Alliance", standing = "Honored",
        value = 3378, max = 12000, atWar = false })
    T.eq(#reps.rows, 3, "headers are groups, not rows")
    T.eq(reps.rows[3].group, "Other")
    T.eq({ reps.rows[3].value, reps.rows[3].max }, { 999, 999 }, "exalted: max is never 0")
    T.eq(reps.rows[3].standing, "Exalted")
    local quests = data:query("quests", {})
    T.eq(quests.count, 2)
    T.eq(quests.rows[1], { questId = 261, title = "Down the Scarlet Path", level = 39, zone = "Desolace",
        complete = false, objectives = { { text = "Scarlet Crusaders slain: 4/10", have = 4, need = 10, done = false } } })
    T.eq(quests.rows[2].zone, "Feralas")
    T.eq(quests.rows[2].complete, true)
    local durability = data:query("durability", {})
    T.eq(durability.lowestPercent, 62)
    T.eq(durability.rows[3], { slot = "Hands", current = 28, max = 45, percent = 62 })
    T.eq(data:query("skills", {}), { defense = 229, rows = {
        { skillId = 594, name = "Holy", group = "Class Skills", rank = 1, bonus = 0, max = 1 },
        { skillId = 160, name = "Maces", group = "Weapon Skills", rank = 212, bonus = 5, max = 225 },
        { skillId = 172, name = "Two-Handed Swords", group = "Weapon Skills", rank = 178, bonus = 0,
            max = 225 },
        { skillId = 95, name = "Defense", group = "Weapon Skills", rank = 225, bonus = 4, max = 225 },
        { skillId = 98, name = "Language: Common", group = "Languages", rank = 300, bonus = 0,
            max = 300 },
    } })
    T.eq(data:query("nope", {}), nil)
end)

T.test("queries guarantee what the components need: names, maximums of at least 1, short text", function()
    W.reset()
    local data = Addon.NativeData.new({})
    W.game.player.xpMax = 0                         -- level cap
    W.game.player.name = function() return W.secret() end
    W.game.professions[6].level = function() return W.secret() end
    W.game.questLog[2].title = string.rep("x", 200)
    W.game.durability[1] = { function() return W.secret() end, 70 }
    local player = data:query("player", {})
    T.eq(player.xpMax, 1)
    T.eq(player.name, "Unknown")
    T.eq(data:query("professions", {}).rows[1].level, 0)
    T.eq(#data:query("quests", {}).rows[1].title, 80)
    T.eq(#data:query("durability", {}).rows, 3, "a hidden slot is left out")
    -- A skill with no name or maximum still gives a usable row; no defense reads as null.
    W.game.skills[4] = { id = 160, name = function() return W.secret() end, rank = 5, max = 0 }
    W.game.defense = {}
    local skills = data:query("skills", {})
    T.eq(skills.defense, nil)
    T.eq(#skills.rows, 4, "a skill without a readable name is left out")
    W.game.skills[4] = { name = "Maces", rank = 5, max = 0 }
    T.eq(data:query("skills", {}).rows[2].max, 1)
end)

T.test("ticking a checklist item writes nested state into the store and survives a reload", function()
    Addon.clearDiagnostics()
    FrameCraftDB = nil
    Addon.Persistence.load()
    local store = Addon.Persistence.panel("p1").state
    local view, toolkit, _, errors = setup(store)
    view:setTree(gathering(false), true)
    W.advance(0)
    local check = checkWidget(toolkit, "Check mail")
    W.click(check.button)
    W.advance(0)
    T.eq(errors, {})
    local saved = FrameCraftDB.panels.p1.state
    T.eq(type(saved.components), "table", "the renderer wrote nested state into the saved table")
    T.ok(next(saved.components) ~= nil)
    T.eq(check.button.checked, true)
    T.eq(check.mark.shown, true)

    -- /reload: the saved table goes through validation, a new view is built on it
    Addon.Persistence.load()
    local reloaded = Addon.Persistence.panel("p1").state
    T.eq(reloaded, saved, "nested state passed validation unchanged")
    local view2, toolkit2 = setup(reloaded)
    view2:setTree(gathering(false), true)
    W.advance(0)
    T.eq(checkWidget(toolkit2, "Check mail").button.checked, true)
    T.eq(checkWidget(toolkit2, "Check mail").mark.shown, true)
    T.eq(checkWidget(toolkit2, "Visit trainer").button.checked, false)
    -- and unticking is saved too
    W.click(checkWidget(toolkit2, "Check mail").button)
    W.advance(0)
    Addon.Persistence.load()
    local view3, toolkit3 = setup(Addon.Persistence.panel("p1").state)
    view3:setTree(gathering(false), true)
    W.advance(0)
    T.eq(checkWidget(toolkit3, "Check mail").button.checked, false)
end)

T.test("removed nodes release their widgets to the pool and added nodes reuse them", function()
    local view, toolkit = setup()
    view:setTree(gathering(true), false)
    W.advance(0)
    local withStone = toolkit.liveWidgets
    local stoneBar = barUnder(toolkit, "0 / 20")
    local built = toolkit.built.bar + toolkit.built.text + toolkit.built.check

    view:setTree(gathering(false), false)
    W.advance(0)
    T.eq(toolkit.liveWidgets, withStone - 3, "label, count and bar of the removed tracker")
    T.eq(stoneBar.released, true)
    T.eq(W.scriptCount(stoneBar.frame), 0)
    T.eq(#stoneBar.frame.points, 0)

    view:setTree(gathering(true), false)
    W.advance(0)
    T.eq(toolkit.liveWidgets, withStone)
    T.eq(toolkit.built.bar + toolkit.built.text + toolkit.built.check, built, "nothing new was built")
    T.ok(barUnder(toolkit, "0 / 20") == stoneBar, "the pooled bar came back")
end)

T.test("destroying the panel returns everything and stops listening to the game", function()
    local panel, toolkit, data = live(GATHERING)
    T.ok(toolkit.liveWidgets > 10)
    T.ok(next(data.subs) ~= nil)
    panel:destroy()
    T.eq(toolkit.liveWidgets, 0)
    T.eq(toolkit:getRoot("p1"), nil)
    T.eq(next(data.subs), nil)
    T.eq(W.fire("PLAYER_MONEY"), 0)
    T.eq(W.fire("BAG_UPDATE_DELAYED"), 0)
    T.eq(W.fire("GET_ITEM_INFO_RECEIVED", 3858, true), 0)
end)

-- end to end through Main.lua -------------------------------------------------------------

local function boot(generated)
    for i = 1, #views do views[i].view:destroy() views[i].data:destroy() end
    views = {}
    Addon.stop()
    Addon.clearDiagnostics()
    W.reset()
    FrameCraftDB = nil
    ns.generated = generated
    W.fire("ADDON_LOADED", "FrameCraft")
    W.fire("PLAYER_LOGIN")
    W.fire("PLAYER_ENTERING_WORLD")
    W.advance(0.5)
    return Addon.state
end

local BUNDLED = ns.generated       -- addon/FrameCraft/Generated.lua, loaded by the header

local function runtimeReady()
    return type(ns.OpenUI) == "table" and type(ns.OpenUI.new) == "function"
        and type(FC.Renderer) == "table"
end

T.test("the bundled Generated.lua loads through Main.lua with whatever runtime is in the tree", function()
    local state = boot(BUNDLED)
    T.eq(#state.entries, 1)
    T.eq(state.revision, "bundled-example-1")
    T.eq(W.errors, {}, "no Lua error on the way")
    local shown = 0
    for _, root in pairs(Addon.toolkit.roots) do
        if W.isVisible(root.frame) then shown = shown + 1 end
    end
    T.eq(shown, 1, "exactly one window: the panel, or the diagnostic panel")
    if runtimeReady() then
        T.eq(state.rendered, 1, table.concat(Addon.statusLines(), " / "))
        local root = Addon.toolkit:getRoot(BUNDLED.panels[1].id)
        T.eq(root.titleText.text, "Gathering dashboard")
        T.eq(root.content.width, 320)
        T.ok(Addon.toolkit.liveWidgets >= 15)
        T.eq(Addon.toolkit:getRoot(Addon.DIAGNOSTIC_PANEL_ID), nil)
    else
        T.ok(Addon.toolkit:getRoot(Addon.DIAGNOSTIC_PANEL_ID), "fallback panel")
    end
    Addon.stop()
end)

T.test("an invalid definition next to a valid one does not stop the valid one", function()
    if not runtimeReady() then return end                  -- covered with a fake in test_main.lua
    local state = boot({
        schemaVersion = 1, libraryVersion = BUNDLED.libraryVersion, revision = "mixed",
        panels = {
            { id = "broken", title = "Broken", source = "x = 1\n" },
            { id = "nonsense", title = "Nonsense", source = "this is not openui lang (((" },
            BUNDLED.panels[1],
        },
    })
    T.eq(state.entries[1].status, "failed")
    T.eq(state.entries[2].status, "failed")
    T.eq(state.entries[3].status, "rendered", table.concat(Addon.statusLines(), " / "))
    T.eq(Addon.toolkit:getRoot("broken"), nil)
    T.eq(Addon.toolkit:getRoot("nonsense"), nil)
    T.ok(Addon.toolkit:getRoot(BUNDLED.panels[1].id))
    T.eq(W.errors, {}, "bad definitions are data problems, not Lua errors")
    Addon.stop()
end)

T.test("a definition with problems that still has a root is drawn and flagged in the status", function()
    if not runtimeReady() then return end
    local state = boot({
        schemaVersion = 1, libraryVersion = BUNDLED.libraryVersion, revision = "partial",
        panels = {
            { id = "cut", title = "Cut off", source = "root = Panel(\"Cut off\", [note, " },
            { id = "odd", title = "Odd", source = "root = Panel(\"Odd\", [a, b])\na = Foo(1)\nb = Text(\"kept\")\n" },
        },
    })
    T.eq(W.errors, {})
    local lines = table.concat(Addon.statusLines(), " / ")
    T.eq(state.entries[2].status, "rendered", lines)
    T.ok((state.entries[2].errors or 0) >= 1, lines)
    T.ok(string.find(lines, "2. Odd: shown, unlocked, 1 errors", 1, true), lines)
    if state.entries[1].status == "rendered" then
        T.ok(string.find(lines, "incomplete definition", 1, true), lines)
    end
    Addon.stop()
end)
