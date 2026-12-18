-- Layout and colour constants shared by the game and the preview.
local _, ns = ...
local FC = ns.FrameCraft
local rgb = FC.Colors.rgb

FC.Theme = {
    panelWidth = 280,
    panelMinWidth = 160,
    panelMaxWidth = 600,
    panelPadding = 10,
    panelGap = 8,
    columnGap = 6,
    rowGap = 8,
    maxGap = 32,

    textSize = 12,
    minTextSize = 8,
    maxTextSize = 32,
    headingSize = 13,
    smallSize = 11,

    barHeight = 12,
    barGap = 3,
    checkHeight = 18,
    checkGap = 2,
    labelGap = 6,
    iconGap = 5,
    iconSize = 24,
    portraitSize = 64,
    tabGap = 4,
    tabUnderline = 2,
    sliderHeight = 16,

    -- The game's own palette: HIGHLIGHT_FONT_COLOR body text, NORMAL_FONT_COLOR gold for
    -- headings, and bar fills close to the health, mana and threat colours.
    text = rgb(1, 1, 1),
    muted = rgb(0.62, 0.62, 0.62),
    heading = rgb(1, 0.82, 0),
    money = rgb(1, 0.82, 0),
    bar = rgb(0.15, 0.45, 0.95),
    barGood = rgb(0.1, 0.8, 0.1),
    barWarn = rgb(1, 0.55, 0.1),
    barBad = rgb(0.9, 0.15, 0.15),
    rule = rgb(1, 1, 1, 0.15),
    unknown = "--",
}
