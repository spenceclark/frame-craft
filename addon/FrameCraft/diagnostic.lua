-- Built-in diagnostic panel, drawn straight through the native toolkit and data source.
--
-- Shown when no deployed panel could be rendered: the shared renderer is not part of this
-- build yet, Generated.lua is missing or from another schema, or every panel was skipped.
-- It lists the deployed revision and panel titles, so replacing Generated.lua and typing
-- /reload visibly changes something even without the renderer, and it exercises every widget
-- kind plus the money and bag bindings as a self-test of the native layer.
local _, ns = ...
local Addon = ns.FrameCraft.Addon

local Diagnostic = {}
Addon.Diagnostic = Diagnostic

local floor = math.floor
local formatInt = Addon.formatInt

local WIDTH = 300
local PAD = 10
local GAP = 5
local MAX_LISTED = 12

local GOLD = { 1, 0.82, 0, 1 }
local MUTED = { 0.65, 0.65, 0.65, 1 }
local RED = { 1, 0.35, 0.3, 1 }
local GREEN = { 0.2, 0.8, 0.3, 1 }

-- Copper as "12g 34s 56c"; nil (unknown) stays nil.
function Diagnostic.money(copper)
    if type(copper) ~= "number" or copper ~= copper or copper < 0 then return nil end
    copper = floor(copper)
    local gold = floor(copper / 10000)
    local silver = floor((copper - gold * 10000) / 100)
    local rest = copper - gold * 10000 - silver * 100
    if gold > 0 then
        return formatInt(gold) .. "g " .. formatInt(silver) .. "s " .. formatInt(rest) .. "c"
    elseif silver > 0 then
        return formatInt(silver) .. "s " .. formatInt(rest) .. "c"
    end
    return formatInt(rest) .. "c"
end

-- info = {
--   revision = "...", libraryVersion = "...", reason = "why this panel is shown",
--   panels = { { title = "...", note = "..." or nil } },      -- deployed panels, in order
--   problems = { "..." },                                      -- skipped panels and errors
--   state = table,                                             -- persisted self-test tick
-- }
-- Returns a handle for Diagnostic.destroy.
function Diagnostic.show(toolkit, data, info)
    local root = toolkit:createRoot(Addon.DIAGNOSTIC_PANEL_ID)
    toolkit:setRootProps(root, { title = "FrameCraft " .. Addon.VERSION })
    local handle = { toolkit = toolkit, data = data, root = root, tokens = {}, widgets = {} }
    local inner = WIDTH - PAD * 2
    local y = PAD
    local serial = 0

    local function place(kind, role, x, width, height, props)
        serial = serial + 1
        local widget = toolkit:create(root, kind, "diagnostic#" .. role .. formatInt(serial))
        toolkit:setProps(widget, props)
        toolkit:setRect(widget, x, y, width, height)
        handle.widgets[role] = widget
        return widget
    end

    local function line(role, text, size, color, wrap)
        local maxWidth = nil
        if wrap then maxWidth = inner end
        local _, height = toolkit:measureText(text, size, maxWidth)
        place("text", role, PAD, inner, height, {
            text = text, size = size, color = color, align = "left", wrap = wrap,
        })
        y = y + height + GAP
    end

    local function divider()
        place("rect", "divider", PAD, inner, 1, {})
        y = y + 1 + GAP
    end

    line("revision", "Revision: " .. tostring(info.revision or "none"), 12, GOLD, true)
    line("library", "Library " .. tostring(info.libraryVersion or "?")
        .. ", addon " .. Addon.VERSION, 11, MUTED, false)
    if info.reason then line("reason", info.reason, 11, nil, true) end
    divider()

    local panels = info.panels or {}
    line("heading", "Deployed panels (" .. formatInt(#panels) .. ")", 13, GOLD, false)
    for i = 1, #panels do
        if i > MAX_LISTED then
            line("more", "... and " .. formatInt(#panels - MAX_LISTED) .. " more", 11, MUTED, false)
            break
        end
        local text = "- " .. tostring(panels[i].title)
        if panels[i].note then text = text .. " (" .. tostring(panels[i].note) .. ")" end
        line("panel", text, 12, nil, true)
    end
    if #panels == 0 then
        line("empty", "None. Deploy from FrameCraft Studio, then type /reload.", 12, MUTED, true)
    end
    local problems = info.problems or {}
    for i = 1, #problems do
        if i > 6 then break end
        line("problem", tostring(problems[i]), 11, RED, true)
    end
    divider()

    -- Native self-test: one live text, one live bar, one icon, one tick box.
    local _, rowHeight = toolkit:measureText("Ag", 12, nil)
    if rowHeight < 16 then rowHeight = 16 end
    place("icon", "goldIcon", PAD, 16, 16, { texture = "gold", size = 16 })
    local goldText = place("text", "gold", PAD + 22, inner - 22, rowHeight, {
        text = "Gold: --", size = 12, align = "left", wrap = false,
    })
    y = y + rowHeight + GAP
    local bagBar = place("bar", "bags", PAD, inner, 14, { value = 0, max = 1, text = "Bags: --" })
    y = y + 14 + GAP
    local state = type(info.state) == "table" and info.state or {}
    local check = place("check", "selftest", PAD, inner, 18, {
        label = "Tick me, then /reload: I should stay ticked", checked = state.selfTest == true,
    })
    toolkit:on(check, "toggle", function(checked)
        if checked then state.selfTest = true else state.selfTest = nil end
        toolkit:setProps(check, {
            label = "Tick me, then /reload: I should stay ticked", checked = checked == true,
        })
    end)
    y = y + 18 + GAP
    line("hint", "/framecraft status, lock, unlock, show, hide, reset", 11, MUTED, true)

    toolkit:setRootSize(root, WIDTH, y - GAP + PAD)

    local function refresh()
        if handle.destroyed then return end
        local money = Diagnostic.money(data:get("money"))
        toolkit:setProps(goldText, {
            text = "Gold: " .. (money or "--"), size = 12, align = "left", wrap = false,
            color = money and GOLD or MUTED,
        })
        local bags = data:get("bags")
        if type(bags) == "table" and type(bags.used) == "number" and type(bags.total) == "number" then
            toolkit:setProps(bagBar, {
                value = bags.used, max = bags.total, color = GREEN,
                text = "Bags: " .. formatInt(bags.used) .. " / " .. formatInt(bags.total),
            })
        else
            toolkit:setProps(bagBar, { value = 0, max = 1, text = "Bags: --" })
        end
    end
    handle.refresh = refresh
    local function changed() toolkit:schedule(refresh) end
    handle.tokens[1] = data:subscribe("money", nil, changed)
    handle.tokens[2] = data:subscribe("bags", nil, changed)
    refresh()
    return handle
end

function Diagnostic.destroy(handle)
    if not handle or handle.destroyed then return end
    handle.destroyed = true
    for i = 1, #handle.tokens do
        handle.data:unsubscribe(handle.tokens[i])
    end
    handle.tokens = {}
    handle.toolkit:destroyRoot(handle.root)
end
