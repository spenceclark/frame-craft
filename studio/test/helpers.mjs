// Shared helpers for the Node tests: boot the same vendored VM the page uses and load the
// same Lua files in the same order.
import { existsSync, readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

import { createLuaVM, loadLuaFiles, parseFileList } from "../src/vm.js";

export const studioDir = dirname(dirname(fileURLToPath(import.meta.url)));
export const repoDir = dirname(studioDir);

const require = createRequire(import.meta.url);
export const wasmoon = require(join(studioDir, "vendor", "wasmoon", "index.js"));
export const wasmUri = join(studioDir, "vendor", "wasmoon", "glue.wasm");

/** Files of one `files.txt` list as { name, source }, names relative to the repo root. */
export function listedFiles(relativeDir) {
    const dir = join(repoDir, relativeDir);
    const listing = join(dir, "files.txt");
    if (!existsSync(listing)) return [];
    return parseFileList(readFileSync(listing, "utf8")).map((name) => ({
        name: `${relativeDir}/${name}`,
        source: readFileSync(join(dir, name), "utf8"),
    }));
}

/** The shared tree in load order: lua/openui, the generated library, lua/framecraft. */
export function sharedFiles() {
    const library = join(repoDir, "lua", "generated", "Library.lua");
    return [
        ...listedFiles("lua/openui"),
        ...(existsSync(library) ? [{ name: "lua/generated/Library.lua", source: readFileSync(library, "utf8") }] : []),
        ...listedFiles("lua/framecraft"),
    ];
}

export const studioFiles = () => listedFiles("studio/lua");

export const stubOpenUI = () => ({
    name: "studio/test/fixtures/stub_openui.lua",
    source: readFileSync(join(studioDir, "test", "fixtures", "stub_openui.lua"), "utf8"),
});

/**
 * Boot a VM with the shared tree and the Studio Lua.
 * @param {{ stub?: boolean }} [options]  stub: replace lua/openui with the test double
 */
export async function bootVM({ stub = false } = {}) {
    const vm = await createLuaVM({ wasmoon, wasmUri });
    const shared = sharedFiles();
    const files = stub
        ? [stubOpenUI(), ...shared.filter((file) => !file.name.startsWith("lua/openui/"))]
        : shared;
    loadLuaFiles(vm, [...files, ...studioFiles()]);
    return vm;
}

/** Does the real OpenUI runtime provide the contract API yet? */
export async function realRuntimeReady() {
    const vm = await bootVM();
    try {
        return vm.has("OpenUI.new") && vm.has("FrameCraft.Renderer") && vm.has("FrameCraftLibrary");
    } finally {
        vm.close();
    }
}

/** A surface that records every call and measures text with fixed-pitch metrics. */
export class RecordingSurface {
    constructor() {
        /** @type {any[][]} */
        this.calls = [];
        this.handler = () => undefined;
        /** @type {Map<number, any>} */
        this.live = new Map();
        /** @type {Map<number, any>} */
        this.roots = new Map();
        for (const name of ["setRootTitle", "setRootSize", "setText", "setBar", "setCheck", "setIcon", "setRectColor", "setSlider", "place", "listen"]) {
            this[name] = (id, ...args) => {
                this.calls.push([name, id, ...args]);
                const target = this.live.get(id) ?? this.roots.get(id);
                if (!target) throw new Error(`${name} for unknown id ${id}`);
                target[name] = args;
            };
        }
    }
    setEventHandler(handler) {
        this.handler = handler;
    }
    createRoot(id, panelId) {
        this.calls.push(["createRoot", id, panelId]);
        this.roots.set(id, { panelId });
    }
    destroyRoot(id) {
        this.calls.push(["destroyRoot", id]);
        this.roots.delete(id);
    }
    createWidget(id, rootId, kind, key) {
        this.calls.push(["createWidget", id, rootId, kind, key]);
        if (!this.roots.has(rootId)) throw new Error(`createWidget under unknown root ${rootId}`);
        for (const w of this.live.values()) {
            if (w.key === key) throw new Error(`duplicate live widget key ${key}`);
        }
        this.live.set(id, { id, kind, key });
    }
    release(id) {
        this.calls.push(["release", id]);
        if (!this.live.delete(id)) throw new Error(`release of unknown id ${id}`);
    }
    measureText(text, size, maxWidth) {
        const width = text.length * size * 0.5;
        const line = Math.round(size * 1.25);
        if (maxWidth === null || maxWidth <= 0 || width <= maxWidth) return [width, line];
        return [maxWidth, Math.ceil(width / maxWidth) * line];
    }
    count(name) {
        return this.calls.filter((call) => call[0] === name).length;
    }
    byKey() {
        return Object.fromEntries([...this.live.values()].map((w) => [w.key, w]));
    }
    find(predicate) {
        return [...this.live.values()].find(predicate);
    }
}

export const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
