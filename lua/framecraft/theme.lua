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

    text = rgb(0.92, 0.92, 0.92),
    muted = rgb(0.62, 0.62, 0.62),
    heading = rgb(1, 0.82, 0),
    money = rgb(1, 0.82, 0),
    bar = rgb(0.25, 0.55, 1),
    barGood = rgb(0.2, 0.8, 0.3),
    barWarn = rgb(1, 0.5, 0.1),
    barBad = rgb(0.9, 0.2, 0.2),
    unknown = "--",
}
