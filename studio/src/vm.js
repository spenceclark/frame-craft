// @ts-check
// The Lua VM host. JavaScript here is transport only: it boots the VM, hands Lua source files
// to it in load order and passes flat scalar values across. Parsing, validation, layout and
// the decision which widgets exist all happen in Lua.
//
// The VM is wasmoon (PUC-Rio Lua 5.4 compiled to WebAssembly), vendored in ../vendor/wasmoon.
// Loading mirrors src/framecraft/luart.py: every file is a chunk called with
// ("FrameCraft", ns), and the same globals are removed once the loader has been captured.

/** Globals removed after boot. Same list as `_STRIPPED_GLOBALS` in src/framecraft/luart.py. */
export const STRIPPED_GLOBALS = Object.freeze([
    "os",
    "io",
    "debug",
    "package",
    "require",
    "dofile",
    "loadfile",
    "load",
    "loadstring",
    "module",
    "newproxy",
    "collectgarbage",
]);

export const ADDON_NAME = "FrameCraft";

const BOOTSTRAP = `
local send = __fc_send
__fc_send = nil
local loader = loadstring or load
local type, error, gmatch = type, error, string.gmatch
local ns = {}
ns.StudioHost = { send = send }
local function resolve(path)
    local value = ns
    for part in gmatch(path, "[^%.]+") do
        if type(value) ~= "table" then return nil end
        value = value[part]
    end
    return value
end
function __fc_load(source, name)
    local fn, err = loader(source, "@" .. name)
    if not fn then error(err, 0) end
    fn("${ADDON_NAME}", ns)
end
function __fc_call(path, ...)
    local fn = resolve(path)
    if type(fn) ~= "function" then error("ns." .. path .. " is not a function", 0) end
    return fn(...)
end
function __fc_has(path)
    return resolve(path) ~= nil
end
local stripped = { ${STRIPPED_GLOBALS.map((name) => `"${name}"`).join(", ")} }
for i = 1, #stripped do _G[stripped[i]] = nil end
if string then string.dump = nil end
`;

/**
 * A value that may cross the JS/Lua boundary.
 * @typedef {string | number | boolean | null | undefined} Scalar
 */

/**
 * Receives every command the Lua side sends. Only the "measure" command returns a value
 * (`[width, height]`).
 * @typedef {(op: string, id: number, ...args: Scalar[]) => (void | [number, number])} HostSend
 */

/**
 * @typedef {object} LuaVM
 * @property {string} luaVersion             for example "Lua 5.4"
 * @property {string[]} loaded               names of the chunks loaded so far, in order
 * @property {(name: string, source: string) => void} loadChunk   compile and run with ("FrameCraft", ns)
 * @property {(path: string, ...args: Scalar[]) => any} call      call ns.<path>(...)
 * @property {(path: string) => boolean} has                      is ns.<path> defined
 * @property {(send: HostSend) => void} setHost                   replace the command receiver
 * @property {() => void} close
 */

/**
 * Two wasmoon quirks on the way into Lua: it passes strings as C strings, so a NUL would
 * silently cut the text (replaced with U+FFFD), and it cannot push `null` (sent as nil).
 */
function safe(/** @type {Scalar} */ value) {
    if (value === null) return undefined;
    return typeof value === "string" && value.includes("\u0000")
        ? value.replaceAll("\u0000", "\uFFFD")
        : value;
}

/** Lua errors come back as "file:line: message" plus a traceback. Keep the first line. */
export function luaErrorMessage(/** @type {unknown} */ error) {
    const text = error instanceof Error ? error.message : String(error);
    return text.split("\n")[0];
}

/**
 * Boot a sandboxed Lua VM.
 * @param {object} options
 * @param {any} options.wasmoon      the wasmoon module (`globalThis.wasmoon` in the page)
 * @param {string} options.wasmUri   URL (browser) or file path (Node) of the vendored glue.wasm
 * @param {HostSend} [options.send]  receiver of Lua commands
 * @returns {Promise<LuaVM>}
 */
export async function createLuaVM({ wasmoon, wasmUri, send }) {
    if (!wasmoon || typeof wasmoon.LuaFactory !== "function") {
        throw new Error("The Lua VM (vendor/wasmoon/index.js) is not loaded.");
    }
    const factory = new wasmoon.LuaFactory(wasmUri);
    const engine = await factory.createEngine({
        openStandardLibs: true,
        injectObjects: false,
        enableProxy: false,
        traceAllocations: false,
    });

    /** @type {HostSend} */
    let host = send ?? (() => undefined);
    const luaVersion = String(engine.doStringSync("return _VERSION"));

    engine.global.set("__fc_send", (/** @type {string} */ op, /** @type {number} */ id, /** @type {Scalar[]} */ ...args) => {
        const result = host(op, id, ...args);
        // Two Lua return values (width, height) for "measure".
        return Array.isArray(result) ? wasmoon.LuaMultiReturn.from(result) : undefined;
    });
    engine.doStringSync(BOOTSTRAP);
    const load = engine.global.get("__fc_load");
    const call = engine.global.get("__fc_call");
    const has = engine.global.get("__fc_has");
    engine.doStringSync("__fc_load, __fc_call, __fc_has = nil, nil, nil");

    /** @type {string[]} */
    const loaded = [];
    return {
        luaVersion,
        loaded,
        loadChunk(name, source) {
            load(source, name);
            loaded.push(name);
        },
        call(path, ...args) {
            return call(path, ...args.map(safe));
        },
        has(path) {
            return has(path) === true;
        },
        setHost(next) {
            host = next;
        },
        close() {
            engine.global.close();
        },
    };
}

/**
 * Parse a `files.txt` load list (one name per line, `#` comments), like `read_file_list` in
 * src/framecraft/luart.py.
 * @param {string} text
 * @returns {string[]}
 */
export function parseFileList(text) {
    /** @type {string[]} */
    const names = [];
    for (const raw of text.split(/\r?\n/)) {
        const name = raw.split("#", 1)[0].trim();
        if (name) names.push(name);
    }
    return names;
}

/**
 * Load Lua sources in order.
 * @param {LuaVM} vm
 * @param {{ name: string, source: string }[]} files
 */
export function loadLuaFiles(vm, files) {
    for (const file of files) {
        try {
            vm.loadChunk(file.name, file.source);
        } catch (error) {
            throw new Error(`Lua load failed in ${file.name}: ${luaErrorMessage(error)}`);
        }
    }
}
