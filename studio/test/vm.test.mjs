// The Lua VM host: same vendored VM as the page, loaded the way src/framecraft/luart.py loads.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";

import { createLuaVM, loadLuaFiles, luaErrorMessage, parseFileList, STRIPPED_GLOBALS } from "../src/vm.js";
import { repoDir, sharedFiles, studioFiles, wasmoon, wasmUri } from "./helpers.mjs";

const boot = (send) => createLuaVM({ wasmoon, wasmUri, send });

test("boots the vendored VM from a local file and reports Lua 5.4", async () => {
    const vm = await boot();
    assert.equal(vm.luaVersion, "Lua 5.4");
    vm.close();
});

test("the stripped globals match luart.py", () => {
    const python = readFileSync(join(repoDir, "src", "framecraft", "luart.py"), "utf8");
    const start = python.indexOf("_STRIPPED_GLOBALS");
    const block = python.slice(start, python.indexOf(")", start));
    const names = [...block.matchAll(/"([a-z]+)",/g)].map((m) => m[1]);
    assert.deepEqual([...STRIPPED_GLOBALS], names);
});

test("chunks are called with (\"FrameCraft\", ns) and share one namespace", async () => {
    const vm = await boot();
    vm.loadChunk("a.lua", 'local name, ns = ...\nns.Probe = { name = name, n = select("#", ...) }');
    vm.loadChunk("b.lua", "local _, ns = ...\nfunction ns.Probe.get() return ns.Probe.name .. ns.Probe.n end");
    assert.equal(vm.call("Probe.get"), "FrameCraft2");
    assert.equal(vm.has("Probe.get"), true);
    assert.equal(vm.has("Probe.missing"), false);
    assert.equal(vm.has("Nope.deep.path"), false);
    assert.deepEqual(vm.loaded, ["a.lua", "b.lua"]);
    vm.close();
});

test("host libraries and the loader are gone, and the bootstrap leaves no globals", async () => {
    const vm = await boot();
    vm.loadChunk("probe.lua", `
        local _, ns = ...
        function ns.globals()
            local found = {}
            for _, name in ipairs({ ${STRIPPED_GLOBALS.map((n) => `"${n}"`).join(", ")}, "__fc_send", "__fc_load", "__fc_call", "__fc_has" }) do
                if _G[name] ~= nil then found[#found + 1] = name end
            end
            if string.dump ~= nil then found[#found + 1] = "string.dump" end
            return table.concat(found, ",")
        end`);
    assert.equal(vm.call("globals"), "");
    vm.close();
});

test("Lua errors carry the file name and line", async () => {
    const vm = await boot();
    assert.throws(() => vm.loadChunk("lua/openui/bad.lua", "local = 5"), /lua\/openui\/bad\.lua:1:/);
    vm.loadChunk("lua/x.lua", "local _, ns = ...\nfunction ns.boom()\n  error('kaput')\nend");
    let message = "";
    try {
        vm.call("boom");
    } catch (error) {
        message = luaErrorMessage(error);
    }
    assert.equal(message, "lua/x.lua:3: kaput");
    assert.throws(() => vm.call("not.there"), /ns\.not\.there is not a function/);
    assert.throws(
        () => loadLuaFiles(vm, [{ name: "lua/y.lua", source: "error('at load')" }]),
        /Lua load failed in lua\/y\.lua: lua\/y\.lua:1: at load/,
    );
    vm.close();
});

test("only flat scalars cross: arguments, nil, booleans, and two results for measure", async () => {
    const seen = [];
    const vm = await boot((op, id, ...args) => {
        seen.push([op, id, ...args]);
        if (op === "measure") return [12.5, 40];
    });
    vm.loadChunk("probe.lua", `
        local _, ns = ...
        function ns.run()
            ns.StudioHost.send("props.text", 7, "héllo → 世界", 12, "left", true, nil, nil, nil, nil)
            local w, h = ns.StudioHost.send("measure", 0, "Ag", 12, nil)
            local nothing = ns.StudioHost.send("create", 1, 2, "text", "k")
            return w .. "x" .. h .. tostring(nothing)
        end
        function ns.echo(s) return s .. "|" .. #s end`);
    assert.equal(vm.call("run"), "12.5x40nil");
    assert.deepEqual(seen[0], ["props.text", 7, "héllo → 世界", 12, "left", true, null, null, null, null]);
    assert.deepEqual(seen[1], ["measure", 0, "Ag", 12, null]);
    assert.equal(vm.call("echo", "→🎉"), "→🎉|7");
    // wasmoon passes C strings: a NUL would cut the text, so it is replaced on the way in.
    assert.equal(vm.call("echo", "a\u0000b"), "a\uFFFDb|5");
    // null and undefined both arrive as nil, in any position.
    vm.loadChunk("types.lua", `
        local _, ns = ...
        function ns.types(...)
            local out = {}
            for i = 1, select("#", ...) do out[i] = type((select(i, ...))) end
            return table.concat(out, ",")
        end`);
    assert.equal(vm.call("types", "money", null, 5, undefined, true), "string,nil,number,nil,boolean");
    vm.close();
});

test("a JavaScript error in the host is an ordinary Lua error", async () => {
    const vm = await boot((op) => {
        if (op === "bad") throw new Error("surface broke");
    });
    vm.loadChunk("probe.lua", `
        local _, ns = ...
        function ns.try() local ok, err = pcall(ns.StudioHost.send, "bad", 0); return tostring(ok) .. ":" .. tostring(err) end`);
    assert.match(vm.call("try"), /^false:.*surface broke/);
    vm.close();
});

test("parseFileList reads files.txt like luart.read_file_list", () => {
    assert.deepEqual(parseFileList("# comment\ninit.lua\r\n  lexer.lua  # trailing\n\n#x.lua\n"), ["init.lua", "lexer.lua"]);
});

test("the shared tree and the Studio Lua load in order without errors", async () => {
    const vm = await boot();
    const files = [...sharedFiles(), ...studioFiles()];
    assert.ok(files.length >= 6);
    loadLuaFiles(vm, files);
    assert.equal(vm.has("Studio.PreviewToolkit"), true);
    assert.equal(vm.has("Studio.MockData"), true);
    assert.equal(vm.has("Studio.start"), true);
    assert.equal(vm.has("FrameCraft.Renderer"), true);
    assert.equal(vm.has("FrameCraft.isDeployable"), true);
    assert.equal(vm.has("FrameCraftLibrary"), true);
    vm.close();
});
