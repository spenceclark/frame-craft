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

Components.Text = {
    measure = function(view, inst, width)
        local size = num(inst.props.size, Theme.textSize, Theme.minTextSize, Theme.maxTextSize)
        local text = str(inst.props.content, "")
        local _, height = view:measureText(text, size, width)
        inst.size, inst.text = size, text
        return height
    end,
    paint = function(view, inst, x, y, width, height)
        view:widget(inst, "text", "text", x, y, width, height, {
            text = inst.text, size = inst.size,
            color = Colors.resolve(inst.props.color, Theme.text),
            align = "left", wrap = true,
        })
    end,
}

-- Shared by ProgressBar, BagCapacity and ItemTracker: a label, a right-aligned count and a bar.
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
        paintMeter(view, inst, x, y, width, str(props.label, ""), props.value, props.maximum,
            Colors.resolve(props.color, Theme.bar))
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

---------------------------------------------------------------------------------------------
-- Live game data. Values come from the data source; nil means unknown, never zero.

Components.GoldBalance = {
    measure = function(view, inst)
        inst.line = lineHeight(view, Theme.textSize)
        return inst.line
    end,
    paint = function(view, inst, x, y, width)
        local amount = Util.money(view:read(inst, "money", nil))
        local value = amount or Theme.unknown
        local valueWidth = view:measureText(value, Theme.textSize, nil)
        valueWidth = math.min(math.floor(valueWidth + 0.5), width)
        local labelWidth = width - valueWidth - Theme.labelGap
        if labelWidth < 0 then labelWidth = 0 end
        view:widget(inst, "label", "text", x, y, labelWidth, inst.line, {
            text = str(inst.props.label, "Gold"), size = Theme.textSize, color = Theme.text,
            align = "left", wrap = false,
        })
        view:widget(inst, "value", "text", x + width - valueWidth, y, valueWidth, inst.line, {
            text = value, size = Theme.textSize, color = amount and Theme.money or Theme.muted,
            align = "right", wrap = false,
        })
    end,
}

Components.BagCapacity = {
    measure = measureMeter,
    paint = function(view, inst, x, y, width)
        local bags = view:read(inst, "bags", nil)
        local used, total
        if type(bags) == "table" then used, total = bags.used, bags.total end
        local color = Theme.barGood
        if type(used) == "number" and type(total) == "number" and total > 0 then
            local ratio = used / total
            if ratio >= 0.95 then color = Theme.barBad elseif ratio >= 0.8 then color = Theme.barWarn end
        end
        paintMeter(view, inst, x, y, width, str(inst.props.label, "Bags"), used, total, color)
    end,
}

Components.ItemTracker = {
    measure = measureMeter,
    paint = function(view, inst, x, y, width)
        local props = inst.props
        local itemId, goal = props.itemId, props.goal
        local item = type(itemId) == "number" and view:read(inst, "item", itemId) or nil
        local count, name
        if type(item) == "table" then count, name = item.count, item.name end
        local label = str(name, nil)
        if not label then
            label = type(itemId) == "number" and ("Item " .. string.format("%d", math.floor(itemId))) or "Item"
        end
        local color = Theme.bar
        if type(count) == "number" and type(goal) == "number" and count >= goal then
            color = Theme.barGood
        end
        local shown = count
        if type(count) == "number" and type(goal) == "number" and count > goal then
            shown = count -- the count text shows the real number; the bar clamps
        end
        paintMeter(view, inst, x, y, width, label, shown, goal, color)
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
