// @ts-check
// Glue between the Lua VM and a drawing surface. It routes the flat command records the Lua
// toolkit sends (see ../lua/preview_toolkit.lua) to the surface, and page events back to Lua.
// It decides nothing about the UI: which widgets exist and where they sit comes from Lua.

import { luaErrorMessage } from "./vm.js";

/** @typedef {import("./vm.js").LuaVM} LuaVM */
/** @typedef {import("./vm.js").Scalar} Scalar */
/** @typedef {[number, number, number, number] | null} Color   r, g, b, a in 0..1, null = theme default */

/**
 * What a drawing surface implements. `DomSurface` (surface.js) is the real one; tests use a
 * recording one.
 * @typedef {object} Surface
 * @property {(id: number, panelId: string) => void} createRoot
 * @property {(id: number, title: string) => void} setRootTitle
 * @property {(id: number, width: number, height: number) => void} setRootSize
 * @property {(id: number) => void} destroyRoot
 * @property {(id: number, rootId: number, kind: string, key: string) => void} createWidget
 * @property {(id: number, text: string, size: number, align: string, wrap: boolean, color: Color) => void} setText
 * @property {(id: number, value: number, max: number, label: string | null, color: Color) => void} setBar
 * @property {(id: number, label: string, checked: boolean) => void} setCheck
 * @property {(id: number, texture: string | null, itemId: number | null, size: number | null, countdown: string | null) => void} setIcon
 * @property {(id: number, color: Color) => void} setRectColor
 * @property {(id: number, value: number, min: number, max: number, step: number) => void} setSlider
 * @property {(id: number, x: number, y: number, width: number, height: number) => void} place
 * @property {(id: number, event: string) => void} listen
 * @property {(id: number) => void} release
 * @property {(text: string, size: number, maxWidth: number | null) => [number, number]} measureText
 * @property {(handler: (id: number, event: string, value?: boolean | number) => void) => void} setEventHandler
 */

/**
 * @typedef {object} DiagnosticError
 * @property {string} severity
 * @property {string} code
 * @property {string} message
 * @property {string | null} statementId
 * @property {string | null} component
 * @property {string | null} path
 * @property {string | null} hint
 * @property {number | null} line
 * @property {number | null} col
 * @property {string | null} source
 */

/**
 * The Lua result, as far as the page needs it. `ok` and `reason` come from the shared Lua rule
 * `FrameCraft.isDeployable` (docs/contracts.md section 5); the page never re-derives them.
 * @typedef {object} Diagnostics
 * @property {boolean} ok
 * @property {string | null} reason   why not ok: not-finished, incomplete, no-root, errors, unresolved
 * @property {boolean} finished
 * @property {boolean} incomplete
 * @property {boolean} fatal
 * @property {number} nodeCount
 * @property {boolean} hasRoot
 * @property {DiagnosticError[]} errors
 * @property {string[]} unresolved
 * @property {string[]} orphans
 */

/**
 * @typedef {object} MockValue
 * @property {string} topic      money | bags | item
 * @property {number | null} arg item id for "item"
 * @property {string} name
 * @property {number | null} a   copper, used slots or item count
 * @property {number | null} b   total slots for "bags"
 */

/**
 * @typedef {object} RuntimeStatus
 * @property {boolean} openui
 * @property {boolean} library
 * @property {boolean} renderer
 * @property {string | null} libraryId
 * @property {string | null} libraryVersion
 * @property {string | null} runtimeVersion
 * @property {string | null} langVersion
 */

/**
 * @typedef {object} PreviewListeners
 * @property {(diagnostics: Diagnostics) => void} [onDiagnostics]
 * @property {(message: string) => void} [onRuntimeError]   a Lua error (runtime or render)
 * @property {() => void} [onFirstWidget]                    first window or widget shown in this run
 * @property {(message: string) => void} [onWarn]
 */

const str = (/** @type {Scalar} */ v) => (typeof v === "string" ? v : null);
const num = (/** @type {Scalar} */ v) => (typeof v === "number" && Number.isFinite(v) ? v : null);

/** @returns {Color} */
function color(/** @type {Scalar} */ r, /** @type {Scalar} */ g, /** @type {Scalar} */ b, /** @type {Scalar} */ a) {
    if (typeof r !== "number" || typeof g !== "number" || typeof b !== "number") return null;
    return [r, g, b, typeof a === "number" ? a : 1];
}

export class Preview {
    /**
     * @param {object} options
     * @param {LuaVM} options.vm
     * @param {Surface} options.surface
     * @param {(callback: () => void) => void} options.requestFrame  run the callback on the next frame
     * @param {PreviewListeners} [options.listeners]
     */
    constructor({ vm, surface, requestFrame, listeners }) {
        this.vm = vm;
        this.surface = surface;
        this.requestFrame = requestFrame;
        this.listeners = listeners ?? {};
        this.active = false;
        this.disposed = false;
        this.tickRequested = false;
        /** Counters for the current run. */
        this.stats = { commands: 0, created: 0, released: 0, placed: 0 };
        this.firstWidgetSeen = false;
        /** @type {Diagnostics | null} */
        this.diagnostics = null;
        /** @type {Diagnostics | null} */
        this.pendingDiagnostics = null;
        /** @type {MockValue[]} */
        this.mockValues = [];
        this.mockLabel = "";
        /** @type {RuntimeStatus | null} */
        this.status = null;
        /** The window title the Lua renderer last set (the root Panel's title). */
        this.rootTitle = "";
        vm.setHost((op, id, ...args) => this.handle(op, id, args));
        surface.setEventHandler((id, event, value) => this.dispatch(id, event, value));
    }

    /**
     * One command from Lua.
     * @param {string} op
     * @param {number} id
     * @param {Scalar[]} a
     * @returns {void | [number, number]}
     */
    handle(op, id, a) {
        const s = this.surface;
        this.stats.commands += 1;
        switch (op) {
            case "measure":
                return s.measureText(str(a[0]) ?? "", num(a[1]) ?? 12, num(a[2]));
            case "schedule":
                this.requestTick();
                return;
            case "root.create":
                s.createRoot(id, str(a[0]) ?? "");
                return;
            case "root.props":
                this.rootTitle = str(a[0]) ?? "";
                s.setRootTitle(id, this.rootTitle);
                return;
            case "root.size":
                // The window (the root Panel with its title) is on screen from here on.
                s.setRootSize(id, num(a[0]) ?? 0, num(a[1]) ?? 0);
                this.markVisible();
                return;
            case "root.destroy":
                s.destroyRoot(id);
                return;
            case "create":
                this.stats.created += 1;
                s.createWidget(id, num(a[0]) ?? 0, str(a[1]) ?? "", str(a[2]) ?? "");
                return;
            case "props.text":
                s.setText(id, str(a[0]) ?? "", num(a[1]) ?? 12, str(a[2]) ?? "left", a[3] === true, color(a[4], a[5], a[6], a[7]));
                return;
            case "props.bar":
                s.setBar(id, num(a[0]) ?? 0, num(a[1]) ?? 0, str(a[2]), color(a[3], a[4], a[5], a[6]));
                return;
            case "props.check":
                s.setCheck(id, str(a[0]) ?? "", a[1] === true);
                return;
            case "props.icon":
                s.setIcon(id, str(a[0]), num(a[1]), num(a[2]), str(a[3]));
                return;
            case "props.rect":
                s.setRectColor(id, color(a[0], a[1], a[2], a[3]));
                return;
            case "props.slider":
                s.setSlider(id, num(a[0]) ?? 0, num(a[1]) ?? 0, num(a[2]) ?? 1, num(a[3]) ?? 0);
                return;
            case "rect":
                s.place(id, num(a[0]) ?? 0, num(a[1]) ?? 0, num(a[2]) ?? 0, num(a[3]) ?? 0);
                this.stats.placed += 1;
                this.markVisible();
                return;
            case "on":
                s.listen(id, str(a[0]) ?? "");
                return;
            case "release":
                this.stats.released += 1;
                s.release(id);
                return;
            case "diag.begin":
                this.pendingDiagnostics = {
                    ok: false, reason: null, finished: false, incomplete: false, fatal: false,
                    nodeCount: 0, hasRoot: false, errors: [], unresolved: [], orphans: [],
                };
                return;
            case "diag.error":
                this.pendingDiagnostics?.errors.push({
                    severity: str(a[0]) ?? "error",
                    code: str(a[1]) ?? "error",
                    message: str(a[2]) ?? "",
                    statementId: str(a[3]),
                    component: str(a[4]),
                    path: str(a[5]),
                    hint: str(a[6]),
                    line: num(a[7]),
                    col: num(a[8]),
                    source: str(a[9]),
                });
                return;
            case "diag.unresolved":
                this.pendingDiagnostics?.unresolved.push(str(a[0]) ?? "");
                return;
            case "diag.orphan":
                this.pendingDiagnostics?.orphans.push(str(a[0]) ?? "");
                return;
            case "diag.end": {
                const d = this.pendingDiagnostics;
                this.pendingDiagnostics = null;
                if (!d) return;
                d.ok = a[0] === true;
                d.finished = a[1] === true;
                d.incomplete = a[2] === true;
                d.fatal = a[3] === true;
                d.nodeCount = num(a[4]) ?? 0;
                d.hasRoot = a[5] === true;
                d.reason = str(a[6]);
                this.diagnostics = d;
                this.listeners.onDiagnostics?.(d);
                return;
            }
            case "render.error":
                this.listeners.onRuntimeError?.(`Render error: ${str(a[0]) ?? ""}`);
                return;
            case "status":
                this.status = {
                    openui: a[0] === true,
                    library: a[1] === true,
                    renderer: a[2] === true,
                    libraryId: str(a[3]),
                    libraryVersion: str(a[4]),
                    runtimeVersion: str(a[5]),
                    langVersion: str(a[6]),
                };
                return;
            case "mock.begin":
                this.mockValues = [];
                this.mockLabel = str(a[0]) ?? "";
                return;
            case "mock.value":
                this.mockValues.push({ topic: str(a[0]) ?? "", arg: num(a[1]), name: str(a[2]) ?? "", a: num(a[3]), b: num(a[4]) });
                return;
            case "mock.end":
                return;
            case "warn":
                this.listeners.onWarn?.(str(a[0]) ?? "");
                return;
            default:
                this.listeners.onWarn?.(`unknown command ${op}`);
        }
    }

    /** The first thing the Lua renderer put on screen in this run: the window or a widget. */
    markVisible() {
        if (this.firstWidgetSeen) return;
        this.firstWidgetSeen = true;
        this.listeners.onFirstWidget?.();
    }

    /** Ask Lua what is loaded (OpenUI runtime, library, renderer). */
    readStatus() {
        this.status = null;
        this.vm.call("Studio.status");
        return /** @type {RuntimeStatus | null} */ (this.status);
    }

    /** Run a Lua entry point; a Lua error is reported, not thrown. Returns false on error. */
    guarded(/** @type {string} */ path, /** @type {Scalar[]} */ ...args) {
        try {
            this.vm.call(path, ...args);
            return true;
        } catch (error) {
            this.listeners.onRuntimeError?.(luaErrorMessage(error));
            return false;
        }
    }

    /**
     * Start a new panel: the previous one is destroyed, a new Renderer is created in Lua.
     * @param {string} panelId
     * @param {string} title
     */
    start(panelId, title) {
        this.stats = { commands: 0, created: 0, released: 0, placed: 0 };
        this.firstWidgetSeen = false;
        this.diagnostics = null;
        this.rootTitle = "";
        this.active = this.guarded("Studio.start", panelId, title);
        return this.active;
    }

    /** One stream delta, any boundary. */
    append(/** @type {string} */ text) {
        if (!this.active) return false;
        return this.guarded("Studio.append", text);
    }

    /** End of the stream. */
    finish() {
        if (!this.active) return false;
        return this.guarded("Studio.finish");
    }

    stop() {
        this.active = false;
        return this.guarded("Studio.stop");
    }

    requestTick() {
        if (this.tickRequested) return;
        this.tickRequested = true;
        this.requestFrame(() => {
            this.tickRequested = false;
            this.tick();
        });
    }

    /** One frame: run what the renderer scheduled. */
    tick() {
        if (this.disposed) return false;
        return this.guarded("Studio.tick");
    }

    /** The VM is going away: frames that are still queued must not call into it. */
    dispose() {
        this.disposed = true;
        this.active = false;
    }

    /** Run frames now until nothing is scheduled (bounded). */
    flush(maxRounds = 10) {
        for (let i = 0; i < maxRounds; i++) {
            if (!(this.vm.call("Studio.pending") > 0)) return;
            if (!this.tick()) return;
        }
    }

    /**
     * A page event for a widget.
     * @param {number} id
     * @param {string} event
     * @param {boolean | number} [value]
     */
    dispatch(id, event, value) {
        return this.guarded("Studio.dispatch", id, event, value);
    }

    /** The mock values for the "mock data" strip. */
    readMock() {
        this.vm.call("Studio.describeMock");
        return { label: this.mockLabel, values: this.mockValues };
    }

    /**
     * Change a mock value; subscribed components repaint on the next frame.
     * @param {string} topic
     * @param {number | null} arg
     * @param {number} a
     * @param {number} [b]
     */
    poke(topic, arg, a, b) {
        return this.guarded("Studio.poke", topic, arg, a, b);
    }

    resetMock() {
        return this.guarded("Studio.resetMock");
    }

    clearState(/** @type {string} */ panelId) {
        return this.guarded("Studio.clearState", panelId);
    }
}
