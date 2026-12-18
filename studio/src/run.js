// @ts-check
// One "run" = one program going through the Lua preview: a live model stream, a replay of a
// checked-in example, or a saved panel loaded back. This module keeps the state the page
// shows (source so far, status, timings) and the gate for Save. It has no DOM and does not
// look inside the text.

/** @typedef {import("./preview.js").Preview} Preview */
/** @typedef {import("./preview.js").Diagnostics} Diagnostics */

/**
 * - streaming:  text is still arriving
 * - done:       the stream ended properly (`done` event, end of a replay, a loaded panel)
 * - incomplete: the transport failed or the server reported an error; the text is partial
 * - cancelled:  the user stopped it; the text is partial
 * @typedef {"idle" | "streaming" | "done" | "incomplete" | "cancelled"} RunStatus
 */

/**
 * @typedef {object} Run
 * @property {number} seq
 * @property {"model" | "replay" | "panel"} kind
 * @property {string} label
 * @property {string} panelId
 * @property {RunStatus} status
 * @property {string} source          everything appended so far
 * @property {number} deltas
 * @property {number} startedAt
 * @property {number | null} firstDeltaAt
 * @property {number | null} firstVisibleAt   first window or widget shown by the Lua renderer
 * @property {number | null} endedAt
 * @property {string | null} message          why it is incomplete, for the user
 * @property {string | null} runtimeError     a Lua error during this run
 * @property {Diagnostics | null} diagnostics
 */

export class RunController {
    /**
     * @param {object} options
     * @param {Preview} options.preview
     * @param {() => number} [options.now]
     * @param {(run: Run) => void} [options.onChange]
     * @param {(run: Run, text: string) => void} [options.onText]   text appended to the source
     */
    constructor({ preview, now, onChange, onText }) {
        this.preview = preview;
        this.now = now ?? (() => performance.now());
        this.onChange = onChange ?? (() => undefined);
        this.onText = onText ?? (() => undefined);
        this.seq = 0;
        /** @type {Run | null} */
        this.run = null;
        const listeners = preview.listeners;
        listeners.onFirstWidget = () => {
            const run = this.run;
            if (run && run.firstVisibleAt === null) {
                run.firstVisibleAt = this.now();
                this.onChange(run);
            }
        };
        listeners.onDiagnostics = (diagnostics) => {
            const run = this.run;
            if (run) {
                run.diagnostics = diagnostics;
                this.onChange(run);
            }
        };
        listeners.onRuntimeError = (message) => {
            const run = this.run;
            if (run) {
                run.runtimeError ??= message;
                this.onChange(run);
            }
        };
    }

    /**
     * Start a run. Whatever was running before is abandoned: its late text is ignored.
     * @param {{ kind: Run["kind"], label: string, panelId?: string, title?: string }} options
     * @returns {Run}
     */
    begin({ kind, label, panelId = "preview", title = "FrameCraft" }) {
        this.seq += 1;
        /** @type {Run} */
        const run = {
            seq: this.seq, kind, label, panelId, status: "streaming", source: "", deltas: 0,
            startedAt: this.now(), firstDeltaAt: null, firstVisibleAt: null, endedAt: null,
            message: null, runtimeError: null, diagnostics: null,
        };
        this.run = run;
        this.preview.start(panelId, title);
        this.onChange(run);
        return run;
    }

    /** Is this still the current run and still streaming? */
    isLive(/** @type {Run} */ run) {
        return this.run === run && run.status === "streaming";
    }

    /**
     * Append text to a run. Text for a run that is no longer current or no longer streaming
     * (cancelled, superseded) is dropped, so a late network chunk can never be applied twice
     * or to the wrong program.
     * @param {Run} run
     * @param {string} text
     */
    feed(run, text) {
        if (!this.isLive(run) || text === "") return false;
        if (run.firstDeltaAt === null) run.firstDeltaAt = this.now();
        run.source += text;
        run.deltas += 1;
        this.onText(run, text);
        this.preview.append(text);
        this.onChange(run);
        return true;
    }

    /**
     * End a run. The Lua session is finished in every case so the diagnostics describe the
     * text as it stands, but only `done` can ever be saved.
     * @param {Run} run
     * @param {"done" | "incomplete" | "cancelled"} status
     * @param {string} [message]
     */
    end(run, status, message) {
        if (!this.isLive(run)) return false;
        run.status = status;
        run.message = message ?? null;
        run.endedAt = this.now();
        this.preview.finish();
        this.onChange(run);
        return true;
    }

    /** Forget the current run and clear the preview. */
    discard() {
        this.seq += 1;
        this.run = null;
        this.preview.stop();
    }

    /**
     * May the current result be saved (and so deployed)? Only when the stream ended properly
     * AND the shared Lua rule (FrameCraft.isDeployable) accepted the finished result AND
     * nothing failed in the Lua runtime. The server validates again before it writes.
     */
    get canSave() {
        const run = this.run;
        return !!run && run.status === "done" && run.runtimeError === null && run.diagnostics?.ok === true;
    }

    /** Why the current result cannot be saved, for the user. Null when it can. */
    get saveBlockedReason() {
        const run = this.run;
        if (!run) return "Nothing to save yet.";
        if (run.status === "streaming") return "The stream is still running.";
        if (run.status === "cancelled") return "The stream was cancelled, so the program is incomplete.";
        if (run.status === "incomplete") return run.message ?? "The stream did not complete.";
        if (run.runtimeError) return "The Lua runtime reported an error.";
        const d = run.diagnostics;
        if (!d) return "The Lua runtime produced no result.";
        if (d.ok) return null;
        switch (d.reason) {
            case "incomplete":
                return "The program ends inside an unfinished string or bracket.";
            case "no-root":
                return "The program has nothing to render (no root).";
            case "errors":
                return "The program has errors (see diagnostics).";
            case "unresolved":
                return `Unresolved names: ${d.unresolved.join(", ")}.`;
            default:
                return `The Lua validation did not pass (${d.reason ?? "unknown"}).`;
        }
    }
}

/**
 * Cut text into small pieces for a replay. Pieces split between code points, never inside one.
 * @param {string} text
 * @param {number} size  code points per piece
 * @returns {string[]}
 */
export function chunkText(text, size) {
    const points = Array.from(text);
    /** @type {string[]} */
    const chunks = [];
    for (let i = 0; i < points.length; i += size) chunks.push(points.slice(i, i + size).join(""));
    return chunks;
}

/**
 * Replay a complete source through a run in small delayed chunks. Used for the checked-in
 * examples; the page labels it as a replay, never as model output.
 * @param {object} options
 * @param {RunController} options.controller
 * @param {Run} options.run
 * @param {string} options.source
 * @param {number} [options.chunkSize]
 * @param {number} [options.delayMs]
 * @param {(ms: number) => Promise<void>} [options.sleep]
 */
export async function replay({ controller, run, source, chunkSize = 12, delayMs = 30, sleep }) {
    const wait = sleep ?? ((ms) => new Promise((resolve) => setTimeout(resolve, ms)));
    for (const chunk of chunkText(source, chunkSize)) {
        if (!controller.isLive(run)) return false;
        controller.feed(run, chunk);
        await wait(delayMs);
    }
    return controller.end(run, "done");
}
