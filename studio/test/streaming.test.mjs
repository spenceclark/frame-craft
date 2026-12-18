// Gate A: external chunks go into the Lua runtime and the first widget command comes out
// before the last chunk has been appended. Same VM, same Lua files and same Preview glue as
// the page; only the drawing surface is replaced by a recording one.
//
// Two variants of every scenario:
//   - "real runtime": lua/openui + lua/framecraft from the shared tree. SKIPPED (never passed
//     vacuously) while lua/openui does not provide OpenUI.new yet.
//   - "stub parser":  the test double in fixtures/stub_openui.lua instead of lua/openui, with
//     the real renderer core. Proves the JavaScript plumbing independently of the parser.
import assert from "node:assert/strict";
import { test } from "node:test";

import { Preview } from "../src/preview.js";
import { RunController, chunkText, replay } from "../src/run.js";
import { bootVM, realRuntimeReady, RecordingSurface, sleep } from "./helpers.mjs";

const PROGRAM = [
    'root = Panel("Gathering dashboard", [overview, materials, goals], 320)',
    "overview = Row([gold, bags])",
    'gold = Text("Gold: 123g 45s 67c", 12, "gold")',
    'bags = ProgressBar("Bags", 37, 68)',
    "materials = Column([heading, ore, stone])",
    'heading = Text("Materials", 16, "gold")',
    'ore = ProgressBar("Mithril Ore", 23, 50)',
    'stone = ProgressBar("Solid Stone", 12, 20)',
    'goals = Checklist("Tonight", ["Visit trainer", "Gather materials", "Check mail"])',
    "",
].join("\n");

// Live values come from queries, which only the real runtime runs.
const LIVE_PROGRAM = [
    'root = Panel("Gathering dashboard", [overview, ore, goals], 320)',
    "overview = Row([gold, bagSpace])",
    'gold = Text(@Money(money.copper), 12, "gold")',
    'bagSpace = ProgressBar("Bags", bags.used, bags.total)',
    'ore = Column(@Each(items.rows, "i", ProgressBar(i.name, i.count, 50, null, i.icon)))',
    'goals = Checklist("Tonight", ["Visit trainer", "Gather materials", "Check mail"])',
    'money = Query("money", {}, {copper: 0})',
    'bags = Query("bags", {}, {used: 0, free: 0, total: 1, rows: []})',
    'items = Query("items", {itemIds: [3858]}, {rows: []})',
    "",
].join("\n");

const realReady = await realRuntimeReady();
const variants = [
    { name: "real runtime", stub: false, skip: realReady ? false : "lua/openui does not provide OpenUI.new yet" },
    { name: "stub parser", stub: true, skip: false },
];

/** A page without a DOM: frames run on a timer, like requestAnimationFrame. */
async function page(stub) {
    const vm = await bootVM({ stub });
    const surface = new RecordingSurface();
    const warnings = [];
    const preview = new Preview({
        vm,
        surface,
        requestFrame: (callback) => setTimeout(callback, 2),
        listeners: { onWarn: (message) => warnings.push(message) },
    });
    const controller = new RunController({ preview });
    const close = () => {
        preview.dispose();
        vm.close();
    };
    return { vm: { close }, surface, preview, controller, warnings };
}

for (const variant of variants) {
    test(`[${variant.name}] the first widget is drawn before the last chunk arrives`, { skip: variant.skip }, async () => {
        const { vm, surface, controller, warnings } = await page(variant.stub);
        const chunks = chunkText(PROGRAM, 9);
        assert.ok(chunks.length > 20);
        const run = controller.begin({ kind: "model", label: "test stream" });
        const createdAfterChunk = [];
        const placedAfterChunk = [];
        let lastAppendAt = 0;
        for (const chunk of chunks) {
            lastAppendAt = performance.now();
            controller.feed(run, chunk);
            await sleep(6); // network gap: the page gets frames in between
            createdAfterChunk.push(surface.count("createWidget"));
            placedAfterChunk.push(surface.count("place"));
        }
        const firstChunkWithWidget = createdAfterChunk.findIndex((count) => count > 0);
        assert.notEqual(firstChunkWithWidget, -1, "no widget was created while streaming");
        assert.ok(
            firstChunkWithWidget < chunks.length - 1,
            `first widget only after chunk ${firstChunkWithWidget + 1} of ${chunks.length}`,
        );
        // Created is not enough: a widget is hidden until Lua gives it a rectangle.
        const firstChunkWithPlacement = placedAfterChunk.findIndex((count) => count > 0);
        assert.ok(
            firstChunkWithPlacement !== -1 && firstChunkWithPlacement < chunks.length - 1,
            `first widget only placed after chunk ${firstChunkWithPlacement + 1} of ${chunks.length}`,
        );
        // The page's "first visible component" readout also counts the window itself.
        assert.ok(run.firstVisibleAt !== null && run.firstVisibleAt < lastAppendAt, "nothing was visible before the last append");
        assert.equal(run.status, "streaming");
        assert.equal(run.diagnostics?.finished, false);
        assert.equal(controller.canSave, false, "must not be saveable before the stream is done");

        // The window itself (root + title) is there before the stream ends, too.
        assert.equal(surface.count("createRoot"), 1);
        assert.deepEqual([...surface.roots.values()][0].setRootTitle, ["Gathering dashboard"]);

        controller.end(run, "done");
        await sleep(10);
        assert.equal(run.runtimeError, null);
        assert.deepEqual(run.diagnostics?.errors, []);
        assert.deepEqual(run.diagnostics?.unresolved, []);
        assert.equal(run.diagnostics?.ok, true);
        assert.equal(controller.canSave, true);
        assert.equal(run.source, PROGRAM);

        // gold: 2 text; bags, ore, stone: 2 text + bar; heading: 1 text; checklist: title + 3 checks
        const kinds = { text: 0, bar: 0, check: 0 };
        for (const w of surface.live.values()) kinds[w.kind] += 1;
        assert.deepEqual(kinds, { text: 9, bar: 3, check: 3 });
        for (const w of surface.live.values()) {
            assert.ok(w.place, `${w.key} was never placed`);
            const [x, y, width, height] = w.place;
            assert.ok(x >= 0 && y >= 0 && width >= 0 && height > 0 && x + width <= 320, `${w.key} is outside the window`);
        }
        // Stable identity: nothing was destroyed and recreated while the stream grew. A widget
        // key is created at most once and nothing is released, so everything on screen at the
        // end is the element that was first drawn for it.
        const creations = surface.calls.filter((call) => call[0] === "createWidget").map((call) => call[4]);
        assert.equal(new Set(creations).size, creations.length, "a widget key was created twice");
        assert.equal(surface.count("release"), 0);
        assert.deepEqual(warnings, []);
        vm.close();
    });

    test(`[${variant.name}] the result does not depend on where the chunks are cut`, { skip: variant.skip }, async () => {
        const shots = [];
        for (const size of [1, 5, 64, PROGRAM.length]) {
            const { vm, surface, preview, controller } = await page(variant.stub);
            const run = controller.begin({ kind: "model", label: "test stream" });
            for (const chunk of chunkText(PROGRAM, size)) {
                controller.feed(run, chunk);
                preview.flush();
            }
            controller.end(run, "done");
            preview.flush();
            assert.equal(run.diagnostics?.ok, true, `chunk size ${size}`);
            const live = Object.fromEntries(
                Object.entries(surface.byKey()).map(([key, w]) => [key, { ...w, id: undefined }]),
            );
            shots.push({ size, live, root: [...surface.roots.values()][0] });
            vm.close();
        }
        for (const shot of shots.slice(1)) {
            assert.deepEqual(shot.live, shots[0].live, `chunk size ${shot.size}`);
            assert.deepEqual(shot.root, shots[0].root, `chunk size ${shot.size}`);
        }
    });

    const liveSkip = variant.skip || (variant.stub && "the stub parser does not run queries");
    test(`[${variant.name}] page events and mock data reach the Lua program`, { skip: liveSkip }, async () => {
        const { vm, surface, preview, controller } = await page(variant.stub);
        const run = controller.begin({ kind: "panel", label: "loaded", panelId: "panel-a" });
        controller.feed(run, LIVE_PROGRAM);
        controller.end(run, "done");
        await sleep(10);

        const check = surface.find((w) => w.kind === "check" && w.setCheck[0] === "Check mail");
        assert.ok(check && check.listen, "the check widget asked for its toggle event");
        assert.deepEqual(check.setCheck, ["Check mail", false]);
        surface.handler(check.id, "toggle", true); // what a click does in the page
        await sleep(10);
        assert.deepEqual(check.setCheck, ["Check mail", true]);

        const money = surface.find((w) => w.kind === "text" && w.setText[0] === "123g 45s 67c");
        assert.ok(money, "the mock money is shown");
        const mock = preview.readMock();
        assert.match(mock.label.toLowerCase(), /mock/);
        assert.deepEqual(mock.values.slice(0, 3).map((v) => [v.topic, v.arg, v.a, v.b]), [
            ["money", null, 1234567, null],
            ["bags", null, 37, 68],
            ["item", 3858, 23, null],
        ]);
        const created = surface.count("createWidget");
        preview.poke("money", null, 990000);
        preview.poke("item", 3858, 50);
        preview.flush();
        assert.equal(run.runtimeError, null);
        assert.equal(money.setText[0], "99g 0s 0c");
        assert.ok(surface.find((w) => w.kind === "text" && w.setText[0] === "50 / 50"));
        assert.equal(surface.count("createWidget"), created, "a data change must repaint in place");

        // A new run under the same panel id keeps the tick; every old widget is released.
        const again = controller.begin({ kind: "panel", label: "loaded", panelId: "panel-a" });
        controller.feed(again, LIVE_PROGRAM);
        controller.end(again, "done");
        await sleep(10);
        assert.equal(surface.count("destroyRoot"), 1);
        assert.equal(surface.roots.size, 1);
        const sameCheck = surface.find((w) => w.kind === "check" && w.setCheck[0] === "Check mail");
        assert.deepEqual(sameCheck.setCheck, ["Check mail", true]);
        controller.discard();
        assert.equal(surface.live.size, 0);
        assert.equal(surface.roots.size, 0);
        vm.close();
    });

    test(`[${variant.name}] a cut stream stays visible but can never be saved`, { skip: variant.skip }, async () => {
        const { vm, surface, controller } = await page(variant.stub);
        const run = controller.begin({ kind: "model", label: "test stream" });
        const cut = PROGRAM.slice(0, PROGRAM.indexOf("ore = "));
        for (const chunk of chunkText(cut, 16)) {
            controller.feed(run, chunk);
            await sleep(3);
        }
        controller.end(run, "incomplete", "The connection was lost while streaming.");
        await sleep(10);
        assert.equal(run.source, cut, "the partial source is kept");
        assert.ok(surface.live.size > 0, "what was rendered stays on screen");
        assert.equal(run.status, "incomplete");
        assert.equal(controller.canSave, false);
        assert.equal(controller.saveBlockedReason, "The connection was lost while streaming.");
        // Late text for an ended run is dropped.
        assert.equal(controller.feed(run, 'ore = ProgressBar("Mithril Ore", 23, 50)\n'), false);
        assert.equal(run.source, cut);
        vm.close();
    });

    test(`[${variant.name}] a valid-looking program is still not saveable when the stream was cancelled`, { skip: variant.skip }, async () => {
        const { vm, controller } = await page(variant.stub);
        const run = controller.begin({ kind: "model", label: "test stream" });
        // Complete lines only: Lua alone would accept this text once finished.
        controller.feed(run, 'root = Panel("Short", [note])\nnote = Text("hello")\n');
        controller.end(run, "cancelled");
        await sleep(10);
        assert.equal(run.diagnostics?.finished, true);
        assert.equal(run.diagnostics?.ok, true, "the text itself is a valid program");
        assert.equal(controller.canSave, false, "but a cancelled stream is never saveable");
        assert.match(controller.saveBlockedReason, /cancelled/);
        vm.close();
    });

    test(`[${variant.name}] an example replay goes through the same path in chunks`, { skip: variant.skip }, async () => {
        const { vm, surface, controller } = await page(variant.stub);
        const run = controller.begin({ kind: "replay", label: "Replay of example" });
        let placedDuringReplay = 0;
        const finished = replay({
            controller, run, source: PROGRAM, chunkSize: 12, delayMs: 3,
            sleep: async (ms) => {
                await sleep(ms);
                if (run.status === "streaming") placedDuringReplay = surface.count("place");
            },
        });
        assert.equal(await finished, true);
        await sleep(10);
        assert.ok(placedDuringReplay > 0, "widgets appeared while the replay was still running");
        assert.ok(run.deltas > 10);
        assert.equal(run.kind, "replay");
        assert.equal(controller.canSave, true);
        vm.close();
    });

    test(`[${variant.name}] a superseded run cannot write into the new one`, { skip: variant.skip }, async () => {
        const { vm, controller } = await page(variant.stub);
        const first = controller.begin({ kind: "model", label: "first" });
        controller.feed(first, 'root = Panel("First", [a])\n');
        const second = controller.begin({ kind: "model", label: "second" });
        assert.equal(controller.feed(first, 'a = Text("late")\n'), false);
        assert.equal(controller.end(first, "done"), false);
        controller.feed(second, 'root = Panel("Second", [b])\nb = Text("x")\n');
        controller.end(second, "done");
        await sleep(10);
        assert.equal(second.source, 'root = Panel("Second", [b])\nb = Text("x")\n');
        assert.equal(controller.run, second);
        assert.equal(controller.canSave, true);
        vm.close();
    });
}

test("without a renderer the run reports a Lua error instead of pretending", async () => {
    const { createLuaVM, loadLuaFiles } = await import("../src/vm.js");
    const { studioFiles, wasmoon, wasmUri } = await import("./helpers.mjs");
    const vm = await createLuaVM({ wasmoon, wasmUri });
    loadLuaFiles(vm, studioFiles()); // no shared tree at all
    const preview = new Preview({ vm, surface: new RecordingSurface(), requestFrame: (cb) => setTimeout(cb, 1) });
    const controller = new RunController({ preview });
    const status = preview.readStatus();
    assert.deepEqual([status.openui, status.library, status.renderer], [false, false, false]);
    const run = controller.begin({ kind: "model", label: "x" });
    controller.feed(run, "root = Panel()\n");
    controller.end(run, "done");
    assert.match(run.runtimeError, /renderer core .* is not loaded/);
    assert.equal(controller.canSave, false);
    vm.close();
});

test("chunkText never splits a code point", () => {
    const text = "a🎉b→c世界";
    for (let size = 1; size <= 4; size++) {
        const chunks = chunkText(text, size);
        assert.equal(chunks.join(""), text);
        for (const chunk of chunks) assert.equal(chunk.isWellFormed(), true);
    }
});
