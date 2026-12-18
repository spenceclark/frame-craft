-- FrameCraft Studio preview: the browser side of the renderer core (docs/contracts.md section 5).
-- Pure Lua (5.1 / 5.3 / 5.4). Everything here talks to the page through one host table,
-- ns.StudioHost = { send = function(op, id, ...) end }, with flat scalar arguments only.
local _, ns = ...

local Studio = ns.Studio or {}
ns.Studio = Studio

Studio.VERSION = "0.1.0"
