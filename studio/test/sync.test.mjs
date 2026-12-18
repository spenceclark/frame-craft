// The Studio Lua embedded for the page must match studio/lua.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";

import { generatedPath, renderStudioLua } from "../scripts/sync-lua.mjs";
import { STUDIO_LUA_FILES } from "../src/generated/studio-lua.js";
import { studioFiles } from "./helpers.mjs";

test("src/generated/studio-lua.js is up to date (run `npm run sync-lua`)", () => {
    assert.equal(readFileSync(generatedPath, "utf8"), renderStudioLua());
});

test("the embedded files are the files.txt list, in order, byte for byte", () => {
    const disk = studioFiles().map((f) => ({ name: f.name, source: f.source.replace(/\r\n/g, "\n") }));
    assert.deepEqual(STUDIO_LUA_FILES, disk);
    assert.ok(disk.length >= 4);
});
