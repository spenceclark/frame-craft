// Copies the pinned Lua VM (wasmoon) out of node_modules into studio/vendor/wasmoon so that
// Studio runs with no build step, no Node and no network. Run with `npm run vendor` after
// changing the pinned version in package.json. The vendored copy is checked in.
import { copyFileSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const studio = dirname(dirname(fileURLToPath(import.meta.url)));
const source = join(studio, "node_modules", "wasmoon");
const target = join(studio, "vendor", "wasmoon");
const pkg = JSON.parse(readFileSync(join(source, "package.json"), "utf8"));

mkdirSync(target, { recursive: true });
copyFileSync(join(source, "dist", "index.js"), join(target, "index.js"));
copyFileSync(join(source, "dist", "glue.wasm"), join(target, "glue.wasm"));
copyFileSync(join(source, "LICENSE"), join(target, "LICENSE"));
writeFileSync(
    join(target, "VERSION.txt"),
    [
        `wasmoon ${pkg.version} (MIT, https://github.com/ceifa/wasmoon)`,
        "PUC-Rio Lua 5.4 compiled to WebAssembly.",
        "Copied unmodified from the npm package by studio/scripts/vendor-vm.mjs:",
        "  dist/index.js  -> index.js   (UMD bundle, defines globalThis.wasmoon)",
        "  dist/glue.wasm -> glue.wasm",
        "",
    ].join("\n"),
);
// The UMD bundle must be read as CommonJS by Node even though studio/ is an ES module package.
writeFileSync(join(target, "package.json"), '{ "type": "commonjs" }\n');
console.log(`vendored wasmoon ${pkg.version} into ${target}`);
