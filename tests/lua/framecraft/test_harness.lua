-- groups:
-- Sanity checks for the Lua test harness and the sandbox itself.
local addonName, ns, T = ...

T.test("chunk receives addon name and namespace", function()
    T.eq(addonName, "FrameCraft")
    T.eq(type(ns), "table")
end)

T.test("sandbox strips host libraries", function()
    T.eq(os, nil)
    T.eq(io, nil)
    T.eq(require, nil)
    T.eq(loadstring, nil)
    T.eq(load, nil)
    T.eq(debug, nil)
end)

T.test("deep equality", function()
    T.eq({ a = { 1, 2, { b = "c" } } }, { a = { 1, 2, { b = "c" } } })
    T.ok(not T.deepEqual({ 1, 2 }, { 1, 2, 3 }))
    T.raises(function() T.eq(1, 2) end)
end)
