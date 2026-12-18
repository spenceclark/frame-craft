-- Component definitions: how each library component measures and paints itself with the
-- toolkit's primitive widgets. Shared by the game and the preview, so both lay out the same.
--
-- A definition is { measure = function(view, inst, width) -> height,
--                   paint   = function(view, inst, x, y, width, height) }.
-- inst.props are the validated props of the node (docs/contracts.md section 4).
local _, ns = ...
local FC = ns.FrameCraft
local Util = FC.Util
local Theme = FC.Theme
local Colors = FC.Colors

local Components = {}
FC.Components = Components

local function str(value, fallback)
    if type(value) == "string" then return value end
    return fallback
end

local function num(value, fallback, low, high)
    if type(value) ~= "number" or value ~= value then return fallback end
    return Util.clamp(value, low, high)
end

local function lineHeight(view, size)
    local _, height = view:measureText("Ag", size, nil)
    return height
end

---------------------------------------------------------------------------------------------
-- Layout

Components.Column = {
    measure = function(view, inst, width)
        local gap = num(inst.props.gap, Theme.columnGap, 0, Theme.maxGap)
        local total, list = view:measureStack(inst.props.children, width, gap)
        inst.list, inst.gap = list, gap
        return total
    end,
    paint = function(view, inst, x, y)
        view:paintStack(inst.list, x, y, inst.gap)
    end,
}

Components.Row = {
    measure = function(view, inst, width)
        local gap = num(inst.props.gap, Theme.rowGap, 0, Theme.maxGap)
        local nodes, count = {}, 0
        local children = inst.props.children
        if type(children) == "table" then
            for i = 1, #children do
                if Util.isNode(children[i]) then
                    count = count + 1
                    nodes[count] = children[i]
                end
            end
        end
        local list, placed, tallest = {}, 0, 0
        if count > 0 then
            local cell = math.floor((width - gap * (count - 1)) / count)
            if cell < 1 then cell = 1 end
            for i = 1, count do
                local height, child = view:measure(nodes[i], cell)
                if child then
                    placed = placed + 1
                    list[placed] = child
                    if height > tallest then tallest = height end
                end
            end
            inst.cell = cell
        end
        inst.list, inst.gap = list, gap
        return tallest
    end,
    paint = function(view, inst, x, y)
        local list = inst.list
        for i = 1, #list do
            view:paint(list[i], x + (i - 1) * (inst.cell + inst.gap), y)
        end
    end,
}

local function childNodes(children)
    local nodes = {}
    if type(children) == "table" then
        for i = 1, #children do
            if Util.isNode(children[i]) then nodes[#nodes + 1] = children[i] end
        end
    end
    return nodes
end

-- Grid: children in rows of `columns` equal cells (1 to 4, default 2), each row as tall as its
-- tallest cell.
Components.Grid = {
    measure = function(view, inst, width)
        local gap = num(inst.props.gap, Theme.rowGap, 0, Theme.maxGap)
        local columns = math.floor(num(inst.props.columns, 2, 1, 4))
        local nodes = childNodes(inst.props.children)
        local cell = math.max(math.floor((width - gap * (columns - 1)) / columns), 1)
        local rows, total = {}, 0
        for start = 1, #nodes, columns do
            local row, tallest = {}, 0
            for i = start, math.min(start + columns - 1, #nodes) do
                local height, child = view:measure(nodes[i], cell)
                if child then
                    row[#row + 1] = child
                    if height > tallest then tallest = height end
                end
            end
            if #row > 0 then
                rows[#rows + 1] = { list = row, height = tallest }
                total = total + tallest
            end
        end
        if #rows > 1 then total = total + gap * (#rows - 1) end
        inst.rows, inst.cell, inst.gap = rows, cell, gap
        return total
    end,
    paint = function(view, inst, x, y)
        for r = 1, #inst.rows do
            local row = inst.rows[r]
            for i = 1, #row.list do
                view:paint(row.list[i], x + (i - 1) * (inst.cell + inst.gap), y)
            end
            y = y + row.height + inst.gap
        end
    end,
}

-- Tabs: a row of tab names and the page of the selected one. The choice is local state (saved
-- with the panel's preferences); only the selected page is measured and painted, and the saved
-- state of the other pages (ticks of a Checklist) is kept.
Components.Tabs = {
    measure = function(view, inst, width)
        local names = {}
        local raw = inst.props.tabs
        if type(raw) == "table" then
            for i = 1, #raw do
                if type(raw[i]) == "string" then names[#names + 1] = raw[i] end
            end
        end
        local pages = childNodes(inst.props.children)
        local count = math.min(#names, #pages)
        if count == 0 then count = #names end
        local state = view:state(inst)
        local selected = type(state.selected) == "number" and math.floor(state.selected) or 1
        if selected < 1 or selected > count then selected = 1 end
        inst.names, inst.count, inst.selected = names, count, selected
        inst.header = lineHeight(view, Theme.textSize) + Theme.tabUnderline + Theme.barGap
        local pageHeight, page = 0, nil
        if pages[selected] then pageHeight, page = view:measure(pages[selected], width) end
        for i = 1, #pages do
            if i ~= selected then view:keepState(pages[i]) end
        end
        inst.page = page
        if count == 0 then return 0 end
        return inst.header + Theme.columnGap + pageHeight
    end,
    paint = function(view, inst, x, y, width)
        local count = inst.count
        if count == 0 then return end
        local gap = Theme.tabGap
        local cell = math.max(math.floor((width - gap * (count - 1)) / count), 1)
        local line = inst.header - Theme.tabUnderline - Theme.barGap
        for i = 1, count do
            local cx = x + (i - 1) * (cell + gap)
            local chosen = i == inst.selected
            view:widget(inst, "tab:" .. string.format("%d", i), "text", cx, y, cell, line, {
                text = inst.names[i] or "", size = Theme.textSize,
                color = chosen and Theme.heading or Theme.muted, align = "center", wrap = false,
            }, {
                click = function()
                    view:state(inst).selected = i
                    view:invalidate()
                end,
            })
        end
        local ux = x + (inst.selected - 1) * (cell + gap)
        view:widget(inst, "underline", "rect", ux, y + line + 1, cell, Theme.tabUnderline,
            { color = Theme.heading })
        view:widget(inst, "rule", "rect", x, y + line + 1 + Theme.tabUnderline, width, 1,
            { color = Theme.rule })
        if inst.page then view:paint(inst.page, x, y + inst.header + Theme.columnGap) end
    end,
}

-- A Panel used as a child (the root Panel is the window itself) becomes a titled section.
Components.Panel = {
    measure = function(view, inst, width)
        local title = str(inst.props.title, "")
        local titleHeight = 0
        if title ~= "" then
            local _, h = view:measureText(title, Theme.headingSize, width)
            titleHeight = h + Theme.barGap
        end
        local total, list = view:measureStack(inst.props.children, width, Theme.columnGap)
        inst.list, inst.titleHeight, inst.title = list, titleHeight, title
        return titleHeight + total
    end,
    paint = function(view, inst, x, y, width)
        if inst.titleHeight > 0 then
            view:widget(inst, "title", "text", x, y, width, inst.titleHeight - Theme.barGap, {
                text = inst.title, size = Theme.headingSize, color = Theme.heading,
                align = "left", wrap = true,
            })
        end
        view:paintStack(inst.list, x, y + inst.titleHeight, Theme.columnGap)
    end,
}

---------------------------------------------------------------------------------------------
-- Display

-- A game icon (a file id from a query row) as a square at the left. Returns the width it
-- takes, gap included; 0 when the node has no icon.
local function iconId(inst)
    local icon = inst.props.icon
    if type(icon) == "number" and icon == icon and icon >= 1 then return icon end
    return nil
end

local function paintIcon(view, inst, x, y, side)
    local icon = iconId(inst)
    if not icon then return 0 end
    view:widget(inst, "icon", "icon", x, y, side, side, { texture = icon, size = side })
    return side + Theme.iconGap
end

Components.Text = {
    measure = function(view, inst, width)
        local size = num(inst.props.size, Theme.textSize, Theme.minTextSize, Theme.maxTextSize)
        local text = str(inst.props.content, "")
        inst.iconSide = iconId(inst) and lineHeight(view, size) or 0
        local indent = inst.iconSide > 0 and inst.iconSide + Theme.iconGap or 0
        local _, height = view:measureText(text, size, math.max(width - indent, 1))
        inst.size, inst.text = size, text
        return math.max(height, inst.iconSide)
    end,
    paint = function(view, inst, x, y, width, height)
        local indent = paintIcon(view, inst, x, y, inst.iconSide)
        x, width = x + indent, math.max(width - indent, 0)
        view:widget(inst, "text", "text", x, y, width, height, {
            text = inst.text, size = inst.size,
            color = Colors.resolve(inst.props.color, Theme.text),
            align = "left", wrap = true,
        })
    end,
}

-- ProgressBar: a label, a right-aligned count and a bar.
local function measureMeter(view, inst)
    inst.line = lineHeight(view, Theme.textSize)
    return inst.line + Theme.barGap + Theme.barHeight
end

local function paintMeter(view, inst, x, y, width, label, value, maximum, color)
    local known = type(value) == "number" and type(maximum) == "number" and maximum > 0
    local count
    if known then
        count = Util.int(value) .. " / " .. Util.int(maximum)
    else
        count = Theme.unknown
    end
    local countWidth = view:measureText(count, Theme.textSize, nil)
    countWidth = math.min(math.floor(countWidth + 0.5), width)
    local labelWidth = width - countWidth - Theme.labelGap
    if labelWidth < 0 then labelWidth = 0 end
    view:widget(inst, "label", "text", x, y, labelWidth, inst.line, {
        text = label, size = Theme.textSize, color = Theme.text, align = "left", wrap = false,
    })
    view:widget(inst, "count", "text", x + width - countWidth, y, countWidth, inst.line, {
        text = count, size = Theme.textSize, color = known and Theme.text or Theme.muted,
        align = "right", wrap = false,
    })
    local shown, top = 0, 1
    if known then
        top = maximum
        shown = Util.clamp(value, 0, maximum)
    end
    view:widget(inst, "bar", "bar", x, y + inst.line + Theme.barGap, width, Theme.barHeight, {
        value = shown, max = top, color = color,
    })
end

Components.ProgressBar = {
    measure = measureMeter,
    paint = function(view, inst, x, y, width)
        local props = inst.props
        local indent = paintIcon(view, inst, x, y, inst.line + Theme.barGap + Theme.barHeight)
        x, width = x + indent, math.max(width - indent, 0)
        paintMeter(view, inst, x, y, width, str(props.label, ""), props.value, props.maximum,
            Colors.resolve(props.color, Theme.bar))
    end,
}

-- Icon: a game icon (a file id from a query row) as a square, with an optional caption under it.
Components.Icon = {
    measure = function(view, inst, width)
        local size = math.floor(num(inst.props.size, Theme.iconSize, 12, 64))
        if size > width then size = math.max(math.floor(width), 1) end
        local label = str(inst.props.label, "")
        inst.size, inst.label = size, label
        inst.line = label ~= "" and lineHeight(view, Theme.smallSize) or 0
        return size + (label ~= "" and Theme.barGap + inst.line or 0)
    end,
    paint = function(view, inst, x, y, width)
        local icon = iconId(inst)
        local timer = str(inst.props.timer, "")
        view:widget(inst, "icon", "icon", x, y, inst.size, inst.size,
            { texture = icon or "question", size = inst.size, timer = timer ~= "" and timer or nil })
        if inst.label ~= "" then
            view:widget(inst, "label", "text", x, y + inst.size + Theme.barGap, width, inst.line, {
                text = inst.label, size = Theme.smallSize, color = Theme.text,
                align = "left", wrap = false,
            })
        end
    end,
}

-- CharacterPortrait: the game's own portrait of a unit (default the player), drawn by the
-- client; the preview shows a placeholder.
Components.CharacterPortrait = {
    measure = function(view, inst, width)
        local size = math.floor(num(inst.props.size, Theme.portraitSize, 24, 128))
        if size > width then size = math.max(math.floor(width), 1) end
        inst.size = size
        return size
    end,
    paint = function(view, inst, x, y)
        view:widget(inst, "portrait", "icon", x, y, inst.size, inst.size, {
            portrait = str(inst.props.unit, "player"), size = inst.size,
        })
    end,
}

-- Timer: a label and a bar the toolkit runs from a timer key (such as "cooldown:853") taken from
-- a query row. The game draws the bar and its time text from its own duration object, so it
-- keeps counting in combat when the times are secret (docs/spec.md section 7); this code only
-- passes the key along and never sees a time.
Components.Timer = {
    measure = measureMeter,
    paint = function(view, inst, x, y, width)
        local props = inst.props
        local indent = paintIcon(view, inst, x, y, inst.line + Theme.barGap + Theme.barHeight)
        x, width = x + indent, math.max(width - indent, 0)
        view:widget(inst, "label", "text", x, y, width, inst.line, {
            text = str(props.label, ""), size = Theme.textSize, color = Theme.text,
            align = "left", wrap = false,
        })
        view:widget(inst, "timer", "timer", x, y + inst.line + Theme.barGap, width, Theme.barHeight, {
            timer = str(props.timer, ""), color = Colors.resolve(props.color, Theme.bar),
        })
    end,
}

-- UnitBar: a label and a bar of a unit's health or power. The toolkit reads the game's values
-- for the key "health:party1" and hands them straight to the bar, so it stays right in combat
-- when they are secret; this code never sees a value.
local UNIT_BAR_KINDS = { health = Theme.barGood, power = Theme.bar }

Components.UnitBar = {
    measure = measureMeter,
    paint = function(view, inst, x, y, width)
        local props = inst.props
        local indent = paintIcon(view, inst, x, y, inst.line + Theme.barGap + Theme.barHeight)
        x, width = x + indent, math.max(width - indent, 0)
        local kind = str(props.kind, "health")
        if not UNIT_BAR_KINDS[kind] then kind = "health" end
        view:widget(inst, "label", "text", x, y, width, inst.line, {
            text = str(props.label, ""), size = Theme.textSize, color = Theme.text,
            align = "left", wrap = false,
        })
        view:widget(inst, "unit", "unitbar", x, y + inst.line + Theme.barGap, width, Theme.barHeight, {
            unit = kind .. ":" .. str(props.unit, ""),
            color = Colors.resolve(props.color, UNIT_BAR_KINDS[kind]),
        })
    end,
}

---------------------------------------------------------------------------------------------
-- Interactive

-- Stable key per item: its label, with a suffix for repeated labels.
local function itemKeys(items)
    local keys, seen = {}, {}
    for i = 1, #items do
        local label = items[i]
        local n = (seen[label] or 0) + 1
        seen[label] = n
        keys[i] = n == 1 and label or (label .. "\1" .. n)
    end
    return keys
end

Components.Checklist = {
    measure = function(view, inst, width)
        local items, count = {}, 0
        local raw = inst.props.items
        if type(raw) == "table" then
            for i = 1, #raw do
                if type(raw[i]) == "string" then
                    count = count + 1
                    items[count] = raw[i]
                end
            end
        end
        local title = str(inst.props.title, "")
        local titleHeight = 0
        if title ~= "" then
            local _, h = view:measureText(title, Theme.headingSize, width)
            titleHeight = h + Theme.barGap
        end
        inst.items, inst.title, inst.titleHeight = items, title, titleHeight
        local rows = count * Theme.checkHeight
        if count > 1 then rows = rows + (count - 1) * Theme.checkGap end
        return titleHeight + rows
    end,
    paint = function(view, inst, x, y, width)
        if inst.titleHeight > 0 then
            view:widget(inst, "title", "text", x, y, width, inst.titleHeight - Theme.barGap, {
                text = inst.title, size = Theme.headingSize, color = Theme.heading,
                align = "left", wrap = true,
            })
        end
        local state = view:state(inst)
        if type(state.checked) ~= "table" then state.checked = {} end
        local checked = state.checked
        local items = inst.items
        local keys = itemKeys(items)
        local top = y + inst.titleHeight
        for i = 1, #items do
            local key = keys[i]
            -- The widget is identified by position so a label that is still streaming in keeps
            -- its widget; the tick is stored by label so it survives reordering and redeploys.
            view:widget(inst, "item:" .. string.format("%d", i), "check", x, top, width, Theme.checkHeight, {
                label = items[i], checked = checked[key] == true,
            }, {
                toggle = function(value)
                    if value then checked[key] = true else checked[key] = nil end
                    view:invalidate()
                end,
            })
            top = top + Theme.checkHeight + Theme.checkGap
        end
        -- Forget ticks of items that are gone, but only once the program is complete.
        if view.finished then
            local alive = {}
            for i = 1, #keys do alive[keys[i]] = true end
            for key in pairs(checked) do
                if not alive[key] then checked[key] = nil end
            end
        end
    end,
}

-- Slider: a label with the current value and a native slider. value is normally a binding to a
-- state variable ($goal): a change goes through view:setState, so every expression reading the
-- variable updates (and the host saves it). A plain number still makes a working slider whose
-- position is kept as local state.
local function sliderRange(props)
    local low = type(props.min) == "number" and props.min == props.min and props.min or 0
    local high = type(props.max) == "number" and props.max == props.max and props.max or low + 100
    if high < low then low, high = high, low end
    if high == low then high = low + 1 end
    local step = type(props.step) == "number" and props.step == props.step and props.step or 1
    if step < 0 then step = 0 end
    if step > high - low then step = high - low end
    return low, high, step
end

local function snap(value, low, high, step)
    if step > 0 then value = low + math.floor((value - low) / step + 0.5) * step end
    if value < low then value = low elseif value > high then value = high end
    return value
end

Components.Slider = {
    measure = function(view, inst)
        inst.line = lineHeight(view, Theme.textSize)
        return inst.line + Theme.barGap + Theme.sliderHeight
    end,
    paint = function(view, inst, x, y, width)
        local props = inst.props
        local low, high, step = sliderRange(props)
        local raw, binding = props.value, nil
        if type(raw) == "table" and type(raw["$binding"]) == "string" then
            binding = raw["$binding"]
            raw = raw.value
        end
        local state = view:state(inst)
        if not binding and type(state.value) == "number" then raw = state.value end
        -- Shown as stored (only clamped), so the label agrees with every other reader of the
        -- variable even when its default is off the step grid; a drag snaps.
        local value = snap(type(raw) == "number" and raw == raw and raw or low, low, high, 0)
        local label = str(props.label, "")
        local shown
        if value == math.floor(value) then
            shown = Util.int(value)
        else
            shown = (string.format("%.2f", value):gsub("0+$", ""):gsub("%.$", ""))
        end
        view:widget(inst, "label", "text", x, y, width, inst.line, {
            text = label ~= "" and (label .. ": " .. shown) or shown,
            size = Theme.textSize, color = Theme.text, align = "left", wrap = false,
        })
        view:widget(inst, "slider", "slider", x, y + inst.line + Theme.barGap, width,
            Theme.sliderHeight, { value = value, min = low, max = high, step = step }, {
                change = function(chosen)
                    if type(chosen) ~= "number" or chosen ~= chosen then return end
                    chosen = snap(chosen, low, high, step)
                    if binding then
                        view:setState(binding, chosen)
                    else
                        view:state(inst).value = chosen
                        view:invalidate()
                    end
                end,
            })
    end,
}

---------------------------------------------------------------------------------------------
-- A component the library knows but this renderer does not draw yet.

Components.Unsupported = {
    measure = function(view, inst)
        inst.line = lineHeight(view, Theme.smallSize)
        return inst.line
    end,
    paint = function(view, inst, x, y, width)
        view:widget(inst, "text", "text", x, y, width, inst.line, {
            text = "[" .. tostring(inst.type) .. " is not supported here]", size = Theme.smallSize,
            color = Theme.muted, align = "left", wrap = false,
        })
    end,
}
