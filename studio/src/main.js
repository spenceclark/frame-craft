// @ts-check
// FrameCraft Studio page. This file wires controls to the service and to the Lua preview.
// It does not parse OpenUI Lang, validate components, compute layout or decide which widgets
// exist: the generated text goes into the Lua VM as it arrives and Lua answers with draw
// commands (preview.js, surface.js) and diagnostics.

import { ApiError, createApi, describeDetails } from "./api.js";
import { STUDIO_LUA_FILES } from "./generated/studio-lua.js";
import { Preview } from "./preview.js";
import { RunController, replay } from "./run.js";
import { streamGenerate } from "./sse.js";
import { DomSurface } from "./surface.js";
import { createLuaVM, loadLuaFiles, luaErrorMessage } from "./vm.js";

/** @typedef {import("./api.js").Panel} Panel */
/** @typedef {import("./api.js").DeploymentStatus} DeploymentStatus */
/** @typedef {import("./run.js").Run} Run */

// -- small DOM helpers ------------------------------------------------------------------------

/**
 * @template {HTMLElement} T
 * @param {string} id
 * @returns {T}
 */
function $(id) {
    const el = document.getElementById(id);
    if (!el) throw new Error(`missing element #${id}`);
    return /** @type {T} */ (el);
}

/**
 * Create an element. Children are nodes or strings; strings always become text nodes, so
 * model output and server text can never turn into markup.
 * @param {string} tag
 * @param {Record<string, any>} [attrs]
 * @param {...(Node | string | null | undefined | false)} children
 * @returns {HTMLElement}
 */
function h(tag, attrs = {}, ...children) {
    const el = document.createElement(tag);
    for (const [key, value] of Object.entries(attrs)) {
        if (value === null || value === undefined || value === false) continue;
        if (key === "class") el.className = value;
        else if (key.startsWith("on")) el.addEventListener(key.slice(2), value);
        else if (value === true) el.setAttribute(key, "");
        else el.setAttribute(key, String(value));
    }
    for (const child of children) {
        if (child !== null && child !== undefined && child !== false) el.append(child);
    }
    return el;
}

/** @param {HTMLElement} el @param {...(Node | string)} children */
function fill(el, ...children) {
    el.replaceChildren(...children);
}

/** @param {HTMLElement} el @param {string | null} text */
function showText(el, text) {
    el.hidden = text === null || text === "";
    el.textContent = text ?? "";
}

const ms = (/** @type {number} */ value) => (value >= 1000 ? `${(value / 1000).toFixed(2)} s` : `${Math.round(value)} ms`);

// -- elements ---------------------------------------------------------------------------------

const els = {
    chips: $("status-chips"),
    banner: $("boot-banner"),
    prompt: /** @type {HTMLTextAreaElement} */ ($("prompt")),
    editMode: /** @type {HTMLInputElement} */ ($("edit-mode")),
    model: /** @type {HTMLSelectElement} */ ($("model")),
    generationNote: $("generation-note"),
    generate: /** @type {HTMLButtonElement} */ ($("generate")),
    cancel: /** @type {HTMLButtonElement} */ ($("cancel")),
    examples: $("examples"),
    saveTitle: /** @type {HTMLInputElement} */ ($("save-title")),
    saveNew: /** @type {HTMLButtonElement} */ ($("save-new")),
    saveUpdate: /** @type {HTMLButtonElement} */ ($("save-update")),
    discard: /** @type {HTMLButtonElement} */ ($("discard")),
    saveNote: $("save-note"),
    saveError: $("save-error"),
    panels: $("panels"),
    panelCount: $("panel-count"),
    targetDetails: /** @type {HTMLDetailsElement} */ ($("target-details")),
    targetSummary: $("target-summary"),
    targetView: $("target-view"),
    targetPath: /** @type {HTMLInputElement} */ ($("target-path")),
    targetSet: /** @type {HTMLButtonElement} */ ($("target-set")),
    deploy: /** @type {HTMLButtonElement} */ ($("deploy")),
    rollback: /** @type {HTMLButtonElement} */ ($("rollback")),
    deployNote: $("deploy-note"),
    deployResult: $("deploy-result"),
    deployError: $("deploy-error"),
    runStatus: $("run-status"),
    runLabel: $("run-label"),
    stage: $("stage"),
    previewCard: $("preview-card"),
    expanded: /** @type {HTMLDialogElement} */ ($("expanded-preview")),
    expand: $("expand"),
    timings: $("timings"),
    runMessage: $("run-message"),
    mockReset: /** @type {HTMLButtonElement} */ ($("mock-reset")),
    mockLabel: $("mock-label"),
    mockControls: $("mock-controls"),
    source: $("source"),
    sourceMeta: $("source-meta"),
    diagSummary: $("diag-summary"),
    diagnostics: $("diagnostics"),
};

// -- developer views --------------------------------------------------------------------------

// Example replays, stream timings, the mock character, the source and the diagnostics are
// developer views: hidden unless Studio is opened with ?dev in the address (or ?debug).
const DEV = (() => {
    const params = new URLSearchParams(location.search);
    return params.has("dev") || params.has("debug");
})();
if (DEV) {
    document.body.classList.add("dev");
    for (const el of document.querySelectorAll(".dev-only")) /** @type {HTMLElement} */ (el).hidden = false;
}

// -- state ------------------------------------------------------------------------------------

const api = createApi();

const state = {
    /** @type {{ generation: boolean, lua: boolean, mock?: boolean } | null} */
    health: null,
    libraryVersion: "",
    /** @type {{ id: string, label: string }[]} */
    models: [],
    /** @type {{ name: string, title: string, source: string }[]} */
    examples: [],
    /** @type {Panel[]} */
    panels: [],
    panelsAvailable: true,
    /** @type {DeploymentStatus | null} */
    deployment: null,
    /** The saved panel the editor is working on (Update writes to this id). */
    /** @type {{ id: string, title: string } | null} */
    currentPanel: null,
    /** Did the user type a title, or may the page fill it from the program? */
    titleTouched: false,
    /**
     * The description that produced the program in the preview: the prompt of the last
     * generation, or the stored description of a loaded panel. Saved with the panel so that
     * loading it later puts the text back in the prompt box. "" for a replayed example.
     */
    runPrompt: "",
    /** @type {AbortController | null} */
    abort: null,
    /** Is a save, deploy or other request in flight? */
    busy: false,
    previewReady: false,
    /** Row ids with an open inline editor or confirmation. */
    /** @type {{ id: string, mode: "rename" | "delete" } | null} */
    rowAction: null,
    confirmRollback: false,
};

/** @type {Preview | null} */
let preview = null;
/** @type {RunController | null} */
let controller = null;

// -- boot -------------------------------------------------------------------------------------

/** A frame for the Lua tick. A timer backs requestAnimationFrame, which pauses in hidden tabs. */
function requestFrame(/** @type {() => void} */ callback) {
    let done = false;
    const run = () => {
        if (done) return;
        done = true;
        callback();
    };
    requestAnimationFrame(run);
    setTimeout(run, 100);
}

/** @param {string} text @param {"error" | "info"} [kind] */
function banner(text, kind = "error") {
    els.banner.hidden = false;
    els.banner.className = kind === "info" ? "banner info" : "banner";
    els.banner.textContent = els.banner.textContent ? `${els.banner.textContent}\n${text}` : text;
}

/** @param {{ text: string, kind?: string, title?: string }[]} chips */
function renderChips(chips) {
    // Healthy-runtime chips are developer detail; everyone sees warnings and failures.
    const shown = DEV ? chips : chips.filter((chip) => !(chip.kind ?? "").split(" ").includes("good"));
    fill(els.chips, ...shown.map((chip) => h("span", { class: `chip ${chip.kind ?? ""}`, title: chip.title }, chip.text)));
}

/** @type {{ text: string, kind?: string, title?: string }[]} */
const chips = [];

async function bootService() {
    try {
        await api.session();
    } catch (error) {
        banner(`The FrameCraft service did not answer: ${error instanceof Error ? error.message : String(error)}`);
        chips.push({ text: "service: offline", kind: "bad" });
        return null;
    }
    const [health, library, models, examples] = await Promise.allSettled([
        api.health(), api.library(), api.models(), api.examples(),
    ]);
    if (health.status === "fulfilled") {
        state.health = health.value;
        if (health.value.mock) {
            chips.push({ text: "DEV MOCK SERVER", kind: "mock", title: "studio/dev/mock-server.mjs: canned stream, in-memory panels, nothing is written to disk." });
        }
        chips.push({ text: "service: ok", kind: "good" });
        if (!health.value.lua) {
            chips.push({ text: "server validation: off", kind: "warn", title: "The service reports that its Lua validator is not available. Saving and deploying will be refused." });
        }
    }
    if (models.status === "fulfilled") state.models = models.value.models ?? [];
    renderModels(models.status === "fulfilled" ? models.value.default : null);
    if (examples.status === "fulfilled") state.examples = examples.value.examples ?? [];
    renderExamples();
    if (library.status === "fulfilled") {
        state.libraryVersion = String(library.value.version ?? "");
        return library.value;
    }
    banner(`The component library could not be loaded: ${library.reason instanceof Error ? library.reason.message : library.reason}`);
    return null;
}

/** @param {{ lua_files?: string[] } | null} library */
async function bootLua(library) {
    const wasmoon = /** @type {any} */ (globalThis).wasmoon;
    const vm = await createLuaVM({ wasmoon, wasmUri: new URL("../vendor/wasmoon/glue.wasm", import.meta.url).href });
    // The shared Lua tree, in the order the service lists it; then the Studio adapters. Each
    // file is a chunk called with ("FrameCraft", ns), exactly as in the game and the tests.
    const urls = library?.lua_files ?? [];
    const sources = await Promise.all(urls.map((url) => api.text(url)));
    loadLuaFiles(vm, urls.map((url, i) => ({ name: url.replace(/^\//, ""), source: sources[i] })));
    loadLuaFiles(vm, STUDIO_LUA_FILES);

    const surface = new DomSurface(els.stage);
    preview = new Preview({
        vm, surface, requestFrame,
        listeners: { onWarn: (message) => console.warn(`[FrameCraft preview] ${message}`) },
    });
    controller = new RunController({
        preview,
        onChange: scheduleRender,
        onText: (_run, text) => appendSource(text),
    });
    const status = preview.readStatus();
    chips.push({ text: `${vm.luaVersion} (wasmoon)`, kind: "good", title: "The preview runs the shared Lua runtime in a WebAssembly build of PUC-Rio Lua. The game runs the same Lua files on Lua 5.1." });
    if (status?.openui && status.library && status.renderer) {
        state.previewReady = true;
        chips.push({
            text: `OpenUI Lang ${status.langVersion ?? "?"} · library ${status.libraryVersion ?? "?"}`,
            kind: "good",
            title: `OpenUI Lua runtime ${status.runtimeVersion ?? "?"}, component library ${status.libraryId ?? "?"} ${status.libraryVersion ?? "?"}`,
        });
    } else {
        const missing = [
            !status?.openui && "the OpenUI runtime (lua/openui)",
            !status?.library && "the component library (lua/generated/Library.lua)",
            !status?.renderer && "the renderer core (lua/framecraft)",
        ].filter(Boolean).join(", ");
        chips.push({ text: "Lua runtime: incomplete", kind: "bad" });
        banner(`The Lua preview cannot render yet. Missing in the VM: ${missing}.`);
    }
    renderMock();
}

async function boot() {
    const library = await bootService();
    try {
        await bootLua(library);
    } catch (error) {
        chips.push({ text: "Lua VM: failed", kind: "bad" });
        banner(`The Lua preview did not start: ${luaErrorMessage(error)}`);
    }
    renderChips(chips);
    await Promise.all([refreshPanels(), refreshDeployment()]);
    render();
}

// -- generate / replay / load -------------------------------------------------------------------

function generationAvailable() {
    return state.models.length > 0 && state.health?.generation !== false;
}

/** @param {string | null} defaultId */
function renderModels(defaultId) {
    fill(els.model, ...state.models.map((m) => h("option", { value: m.id, selected: m.id === defaultId }, m.label || m.id)));
    if (generationAvailable()) {
        showText(els.generationNote, null);
    } else {
        fill(els.model, h("option", { value: "" }, "No model configured"));
        showText(
            els.generationNote,
            "To generate panels, set OPENROUTER_API_KEY or configure a provider in .env and restart Studio. You can still load and deploy saved panels.",
        );
    }
    showModelTitle();
}

// Long model names may be truncated in the closed selector.
function showModelTitle() {
    els.model.title = els.model.selectedOptions[0]?.textContent ?? "";
}

function renderExamples() {
    if (state.examples.length === 0) {
        fill(els.examples, h("li", { class: "empty" }, "No examples found."));
        return;
    }
    fill(els.examples, ...state.examples.map((example) =>
        h("li", {},
            h("div", { class: "row-main" },
                h("span", { class: "row-title", title: example.name }, example.title || example.name),
                h("button", { class: "small", "data-example": example.name, onclick: () => startReplay(example) }, "Replay"),
            ),
        ),
    ));
}

function clearSource() {
    els.source.textContent = "";
}

/** @param {string} text */
function appendSource(text) {
    const pinned = els.source.scrollTop + els.source.clientHeight >= els.source.scrollHeight - 24;
    els.source.append(text);
    if (pinned) els.source.scrollTop = els.source.scrollHeight;
}

function stopActive() {
    state.abort?.abort();
    state.abort = null;
}

async function onGenerate() {
    if (!controller || !state.previewReady || !generationAvailable()) return;
    const prompt = els.prompt.value.trim();
    if (prompt === "") {
        els.prompt.focus();
        return;
    }
    const previous = controller.run;
    const editing = els.editMode.checked && !!previous && previous.source !== "";
    const existingSource = editing && previous ? previous.source : null;
    if (!editing) setCurrentPanel(null);
    stopActive();
    const abort = new AbortController();
    state.abort = abort;
    const modelLabel = els.model.selectedOptions[0]?.textContent ?? "model";
    state.runPrompt = prompt;
    clearSource();
    resetMessages();
    const run = controller.begin({
        kind: "model",
        label: `Model · ${modelLabel}`,
        panelId: state.currentPanel?.id ?? "preview",
        title: state.currentPanel?.title ?? "FrameCraft",
    });
    const body = { prompt, existing_source: existingSource, model_id: els.model.value || null };
    const handlers = { onDelta: (/** @type {string} */ text) => void controller?.feed(run, text) };
    let outcome = await streamGenerate({ body, csrfToken: await api.token(), signal: abort.signal, handlers });
    if (outcome.status === "http" && outcome.code === "csrf_failed" && outcome.deltas === 0) {
        // The service restarted and minted a new token: fetch it and try once more.
        outcome = await streamGenerate({ body, csrfToken: await api.session(), signal: abort.signal, handlers });
    }
    if (state.abort === abort) state.abort = null;
    if (!controller.isLive(run)) return; // cancelled or replaced meanwhile
    if (outcome.status === "done") {
        controller.end(run, "done");
    } else if (outcome.status === "aborted") {
        controller.end(run, "cancelled");
    } else {
        const details = describeDetails(outcome.details);
        controller.end(run, "incomplete", [outcome.message ?? "The stream failed.", ...details].join(" "));
    }
}

function onCancel() {
    const run = controller?.run;
    stopActive();
    if (run && controller?.isLive(run)) controller.end(run, "cancelled");
}

/** @param {{ name: string, title: string, source: string }} example */
function startReplay(example) {
    if (!controller || !state.previewReady) return;
    stopActive();
    setCurrentPanel(null);
    state.runPrompt = "";
    clearSource();
    resetMessages();
    const run = controller.begin({
        kind: "replay",
        label: `Replay of the checked-in example "${example.title || example.name}" (examples/${example.name}.oui). Not model output.`,
        panelId: `example:${example.name}`,
        title: example.title,
    });
    void replay({ controller, run, source: example.source });
}

/** @param {Panel} panel */
function loadPanel(panel) {
    if (!controller || !state.previewReady) return;
    stopActive();
    clearSource();
    resetMessages();
    setCurrentPanel({ id: panel.id, title: panel.title });
    // Put the panel's description back in the prompt box (empty for panels saved without one),
    // so it can be edited and generated again instead of typed from scratch.
    state.runPrompt = panel.prompt ?? "";
    els.prompt.value = state.runPrompt;
    const run = controller.begin({
        kind: "panel",
        label: `Your saved panel "${panel.title}".`,
        panelId: panel.id,
        title: panel.title,
    });
    controller.feed(run, panel.source);
    controller.end(run, "done");
    // A loaded panel is usually reopened to change it: start in edit mode, so the next
    // generation edits this program and Update saves over this panel instead of a new one.
    els.editMode.checked = true;
}

function onDiscard() {
    stopActive();
    controller?.discard();
    setCurrentPanel(null);
    state.runPrompt = "";
    clearSource();
    resetMessages();
    render();
}

/** @param {{ id: string, title: string } | null} panel */
function setCurrentPanel(panel) {
    state.currentPanel = panel;
    state.titleTouched = false;
    els.saveTitle.value = panel?.title ?? "";
    for (const row of els.panels.querySelectorAll("[data-panel-id]")) {
        row.classList.toggle("row-current", row.getAttribute("data-panel-id") === panel?.id);
    }
}

function resetMessages() {
    els.saveError.hidden = true;
}

// -- rendering the run ----------------------------------------------------------------------------

let renderQueued = false;
function scheduleRender() {
    if (renderQueued) return;
    renderQueued = true;
    requestFrame(() => {
        renderQueued = false;
        render();
    });
}

const STATUS_CHIP = {
    streaming: { text: "in progress", kind: "info live" },
    done: { text: "complete", kind: "good" },
    incomplete: { text: "incomplete", kind: "bad" },
    cancelled: { text: "cancelled", kind: "warn" },
    idle: { text: "idle", kind: "" },
};

function render() {
    const run = controller?.run ?? null;
    renderRun(run);
    renderDiagnostics(run);
    renderSaveControls(run);
    renderDeployControls(run);
}

/** @param {Run | null} run */
function renderRun(run) {
    const streaming = run?.status === "streaming";
    const ready = state.previewReady;
    els.generate.disabled = !ready || !generationAvailable();
    els.model.disabled = !generationAvailable();
    els.cancel.disabled = !streaming;
    els.cancel.hidden = !streaming;
    els.discard.disabled = !run;
    for (const button of els.examples.querySelectorAll("button")) button.disabled = !ready;
    const canEdit = !!run && run.status !== "streaming" && run.source !== "";
    els.editMode.disabled = !canEdit;
    if (!canEdit && !streaming) els.editMode.checked = false;

    if (!run) {
        els.runStatus.hidden = true;
        els.runLabel.textContent = "";
        fill(els.timings);
        showText(els.runMessage, null);
        els.sourceMeta.textContent = "";
        return;
    }
    const chip = run.status === "done" && brokenSummary(run.diagnostics ?? null)
        ? { text: "needs a fix", kind: "warn" }
        : STATUS_CHIP[run.status];
    els.runStatus.hidden = false;
    els.runStatus.className = `chip ${chip.kind}`;
    els.runStatus.textContent = chip.text;
    els.runLabel.textContent = DEV || run.kind !== "model" || streaming ? run.label : "";
    els.sourceMeta.textContent = `${run.source.length} characters${streaming ? ", still arriving" : ""}`;

    /** @type {[string, string][]} */
    const cells = [];
    const since = (/** @type {number | null} */ at) => (at === null ? null : at - run.startedAt);
    const first = since(run.firstVisibleAt);
    const firstDelta = since(run.firstDeltaAt);
    const total = since(run.endedAt);
    if (run.kind === "model") {
        cells.push(["First text from the model", firstDelta === null ? "waiting" : ms(firstDelta)]);
        cells.push(["First visible component", first === null ? "waiting" : ms(first)]);
        cells.push(["Total", total === null ? "running" : ms(total)]);
    } else if (run.kind === "replay") {
        cells.push(["First visible component (replay)", first === null ? "waiting" : ms(first)]);
        cells.push(["Replay length", total === null ? "running" : ms(total)]);
    } else {
        cells.push(["Render (single chunk)", first === null ? "waiting" : ms(first)]);
    }
    cells.push([run.kind === "panel" ? "Chunks" : "Deltas", String(run.deltas)]);
    cells.push(["Widgets on screen", String(els.stage.querySelectorAll(".fc-w").length)]);
    fill(els.timings, ...cells.map(([label, value]) => h("div", {}, h("dt", {}, label), h("dd", {}, value))));

    /** @type {string[]} */
    const problems = [];
    if (run.status === "incomplete") {
        problems.push(`${run.message ?? "Generation did not finish."} The panel is incomplete, so it cannot be saved or deployed. Try generating again.`);
    } else if (run.status === "cancelled") {
        problems.push("Cancelled. The partial panel cannot be saved or deployed.");
    }
    const broken = run.status === "done" ? brokenSummary(run.diagnostics ?? null) : null;
    if (broken) problems.push(broken);
    if (run.runtimeError) problems.push(`Lua runtime error: ${run.runtimeError}`);
    showText(els.runMessage, problems.length > 0 ? problems.join("\n") : null);
    els.runMessage.className = run.status === "cancelled" && !run.runtimeError ? "problem warn" : "problem";
}

/**
 * A plain-language warning for a finished program the game would not accept (the developer
 * view's diagnostics list stays behind ?dev). null when the program is fine.
 * @param {import("./preview.js").Diagnostics | null} d
 * @returns {string | null}
 */
function brokenSummary(d) {
    if (!d || d.ok) return null;
    const errors = d.errors.filter((e) => e.severity !== "warning");
    /** @type {string[]} */
    const issues = errors.map((e) => e.message);
    if (d.unresolved.length > 0) issues.push(`it uses ${d.unresolved.join(", ")}, which is never defined`);
    if (!d.hasRoot) issues.push("it has no panel to draw");
    const first = issues[0] ?? "the program is not complete";
    const more = issues.length > 1 ? ` (and ${issues.length - 1} more problem${issues.length === 2 ? "" : "s"})` : "";
    return `Part of this panel is broken, so it can't be saved or deployed: ${first}${more}. Generate again, or tick "Edit the panel in preview" and ask for a fix.`;
}

/** @param {Run | null} run */
function renderDiagnostics(run) {
    const d = run?.diagnostics ?? null;
    if (!run || !d) {
        els.diagSummary.textContent = run ? "Waiting for the first statement." : "No program yet.";
        fill(els.diagnostics);
        return;
    }
    const streaming = run.status === "streaming";
    /** @type {HTMLElement[]} */
    const rows = [];
    for (const e of d.errors) {
        const severity = e.severity === "warning" ? "warning" : "error";
        const where = [
            e.statementId && `statement ${e.statementId}`,
            e.component,
            e.path,
            e.line !== null && `line ${e.line}${e.col !== null ? `:${e.col}` : ""}`,
        ].filter(Boolean).join(" · ");
        rows.push(h("li", { class: "diag" },
            h("div", { class: "diag-head" },
                h("strong", { class: `sev-${severity}` }, severity),
                h("span", { class: "diag-code" }, e.code),
                h("span", {}, e.message),
            ),
            where && h("div", { class: "diag-where" }, where),
            e.hint && h("div", { class: "diag-hint" }, `Hint: ${e.hint}`),
        ));
    }
    if (d.unresolved.length > 0) {
        rows.push(h("li", { class: "diag" },
            h("div", { class: "diag-head" },
                h("strong", { class: streaming ? "sev-info" : "sev-error" }, streaming ? "not defined yet" : "unresolved"),
                h("span", { class: "diag-code" }, d.unresolved.join(", ")),
            ),
            h("div", { class: "diag-where" }, streaming
                ? "Referenced but not received yet. They fill in as the stream continues."
                : "Referenced but never defined."),
        ));
    }
    if (d.incomplete) {
        rows.push(h("li", { class: "diag" },
            h("div", { class: "diag-head" },
                h("strong", { class: streaming ? "sev-info" : "sev-error" }, "incomplete"),
                h("span", {}, "The text ends inside an unfinished string or bracket."),
            ),
        ));
    }
    if (d.orphans.length > 0) {
        rows.push(h("li", { class: "diag" },
            h("div", { class: "diag-head" },
                h("strong", { class: "sev-info" }, "unused"),
                h("span", { class: "diag-code" }, d.orphans.join(", ")),
            ),
            h("div", { class: "diag-where" }, "Defined but not reachable from root."),
        ));
    }
    fill(els.diagnostics, ...rows);
    const counts = `${d.nodeCount} component${d.nodeCount === 1 ? "" : "s"}, ${d.errors.length} diagnostic${d.errors.length === 1 ? "" : "s"}`;
    if (streaming) els.diagSummary.textContent = `Streaming: ${counts} so far.`;
    else if (d.ok) els.diagSummary.textContent = `Valid program: ${counts}.`;
    else els.diagSummary.textContent = `Not valid (${d.reason ?? "unknown"}): ${counts}.`;
}

// -- panel library ----------------------------------------------------------------------------------

/** @param {HTMLElement} box @param {unknown} error */
function showProblem(box, error) {
    const message = error instanceof Error ? error.message : String(error);
    const lines = error instanceof ApiError ? describeDetails(error.details) : [];
    fill(box, h("div", {}, message), lines.length > 0 && h("ul", {}, ...lines.map((line) => h("li", {}, line))) || "");
    box.hidden = false;
}

/**
 * Run a request while the action buttons are disabled; problems go to `box`.
 * @param {HTMLElement} box
 * @param {() => Promise<void>} action
 */
async function withBusy(box, action) {
    if (state.busy) return;
    state.busy = true;
    box.hidden = true;
    render();
    try {
        await action();
    } catch (error) {
        showProblem(box, error);
    } finally {
        state.busy = false;
        render();
    }
}

async function refreshPanels() {
    try {
        state.panels = await api.panels.list();
        state.panelsAvailable = true;
    } catch (error) {
        state.panels = [];
        state.panelsAvailable = !(error instanceof ApiError && (error.status === 404 || error.status === 0));
        if (state.panelsAvailable) showProblem(els.saveError, error);
    }
    renderPanels();
}

async function refreshDeployment() {
    try {
        state.deployment = await api.deployment.status();
    } catch {
        state.deployment = null;
    }
}

/** @param {Run | null} run */
function renderSaveControls(run) {
    const canSave = !!controller && controller.canSave && state.panelsAvailable && !state.busy;
    // Suggest the program's own title (the root Panel's title, as Lua reported it).
    if (!state.titleTouched && !state.currentPanel && run?.status === "done" && preview?.rootTitle) {
        els.saveTitle.value = preview.rootTitle;
    }
    const title = els.saveTitle.value.trim();
    els.saveNew.disabled = !canSave || title === "";
    els.saveUpdate.hidden = !state.currentPanel;
    els.saveUpdate.disabled = !canSave || title === "";
    if (state.currentPanel) els.saveUpdate.title = `Update "${state.currentPanel.title}"`;
    if (!state.panelsAvailable) {
        els.saveNote.textContent = "The panel library is not available on this service.";
    } else if (!run || run.status === "streaming") {
        els.saveNote.textContent = "";
    } else if (controller?.canSave) {
        els.saveNote.textContent = state.currentPanel
            ? `Update replaces "${state.currentPanel.title}". Save as new makes a copy.`
            : "Ready to save to your panels.";
    } else {
        els.saveNote.textContent = `Cannot save: ${controller?.saveBlockedReason ?? ""}`;
    }
}

function renderPanels() {
    els.panelCount.hidden = !state.panelsAvailable;
    els.panelCount.textContent = String(state.panels.length);
    if (!state.panelsAvailable) {
        fill(els.panels, h("li", { class: "empty" }, "The panel library is not available on this service."));
        return;
    }
    if (state.panels.length === 0) {
        fill(els.panels, h("li", { class: "empty" }, "No saved panels yet."));
        return;
    }
    fill(els.panels, ...state.panels.map(panelRow));
}

/** @param {Panel} panel */
function panelRow(panel) {
    const action = state.rowAction?.id === panel.id ? state.rowAction.mode : null;
    const current = state.currentPanel?.id === panel.id;
    const row = h("li", { class: current ? "row-current" : "", "data-panel-id": panel.id });
    if (action === "rename") {
        const input = /** @type {HTMLInputElement} */ (h("input", { type: "text", maxlength: 80, value: panel.title, "aria-label": "New title" }));
        const commit = () => {
            const title = input.value.trim();
            state.rowAction = null;
            if (title === "" || title === panel.title) return renderPanels();
            void withBusy(els.saveError, async () => {
                const updated = await api.panels.update(panel.id, { title });
                if (state.currentPanel?.id === panel.id) {
                    state.currentPanel = { id: panel.id, title: updated.title };
                    if (!state.titleTouched) els.saveTitle.value = updated.title;
                }
                await afterLibraryChange();
            });
        };
        input.addEventListener("keydown", (e) => {
            if (e.key === "Enter") commit();
            if (e.key === "Escape") {
                state.rowAction = null;
                renderPanels();
            }
        });
        row.append(
            h("div", { class: "row-main" }, input),
            h("div", { class: "row-actions" },
                h("button", { class: "small", onclick: commit }, "Save title"),
                h("button", { class: "small", onclick: () => { state.rowAction = null; renderPanels(); } }, "Keep old title"),
            ),
        );
        queueMicrotask(() => input.focus());
        return row;
    }
    const enabled = /** @type {HTMLInputElement} */ (h("input", { type: "checkbox", checked: panel.enabled, title: "Enabled panels are written to the game on Deploy", "aria-label": `Enable ${panel.title}` }));
    enabled.checked = panel.enabled;
    enabled.addEventListener("change", () => {
        void withBusy(els.saveError, async () => {
            await api.panels.update(panel.id, { enabled: enabled.checked });
            await afterLibraryChange();
        });
    });
    row.append(h("div", { class: "row-main" },
        enabled,
        h("span", { class: "row-title", title: panel.title }, panel.title),
        h("span", { class: `chip status-${panel.status}`, title: statusTitle(panel) }, panel.enabled ? panel.status : `${panel.status}, off`),
    ));
    if (action === "delete") {
        row.append(h("div", { class: "row-actions" },
            h("span", { class: "note" }, "Delete this panel from the library? This cannot be undone."),
            h("button", { class: "small danger", onclick: () => {
                state.rowAction = null;
                void withBusy(els.saveError, async () => {
                    await api.panels.remove(panel.id);
                    if (state.currentPanel?.id === panel.id) setCurrentPanel(null);
                    await afterLibraryChange();
                });
            } }, "Delete panel"),
            h("button", { class: "small", onclick: () => { state.rowAction = null; renderPanels(); } }, "Keep it"),
        ));
        return row;
    }
    row.append(h("div", { class: "row-actions" },
        h("button", { class: "small", disabled: !state.previewReady, onclick: () => loadPanel(panel) }, "Load"),
        h("button", { class: "small", onclick: () => { state.rowAction = { id: panel.id, mode: "rename" }; renderPanels(); } }, "Rename"),
        h("button", { class: "small", onclick: () => void withBusy(els.saveError, async () => {
            const suffix = " copy";
            await api.panels.create({ title: panel.title.slice(0, 80 - suffix.length) + suffix, source: panel.source, enabled: false, prompt: panel.prompt ?? "" });
            await afterLibraryChange();
        }) }, "Duplicate"),
        h("button", { class: "small", onclick: () => { state.rowAction = { id: panel.id, mode: "delete" }; renderPanels(); } }, "Delete"),
    ));
    return row;
}

/** @param {Panel} panel */
function statusTitle(panel) {
    if (panel.status === "deployed") return "The deployed file holds exactly this version.";
    if (panel.status === "modified") return "Changed since the last deployment. Deploy to publish the change.";
    return "Not deployed yet.";
}

async function afterLibraryChange() {
    await Promise.all([refreshPanels(), refreshDeployment()]);
}

/** @param {boolean} asNew */
function onSave(asNew) {
    const run = controller?.run;
    if (!controller || !run || !controller.canSave) return;
    const title = els.saveTitle.value.trim();
    const source = run.source;
    const prompt = state.runPrompt;
    void withBusy(els.saveError, async () => {
        const saved = asNew || !state.currentPanel
            ? await api.panels.create({ title, source, enabled: true, prompt })
            : await api.panels.update(state.currentPanel.id, { title, source, prompt });
        state.currentPanel = { id: saved.id, title: saved.title };
        state.titleTouched = false;
        els.saveTitle.value = saved.title;
        await afterLibraryChange();
    });
}

// -- deployment -------------------------------------------------------------------------------------

/**
 * Does the preview hold a complete, valid program that the library does not have yet?
 * Deploy saves it first in that case, so "Deploy" always publishes what is on screen.
 * @param {Run | null} run
 */
function previewIsUnsaved(run) {
    if (!controller?.canSave || !run || !state.panelsAvailable) return false;
    return !state.panels.some((p) => p.id === state.currentPanel?.id && p.source === run.source);
}

/** The title Deploy saves an unsaved preview under. @returns {string} */
function titleForSave() {
    const typed = els.saveTitle.value.trim();
    if (typed !== "") return typed;
    const own = typeof preview?.rootTitle === "string" ? preview.rootTitle.trim() : "";
    return (own || "FrameCraft panel").slice(0, 80);
}

/** @param {Run | null} run */
function renderDeployControls(run) {
    const d = state.deployment;
    if (!d) {
        fill(els.targetView, h("p", { class: "note" }, "The deployment service is not available."));
        els.targetSummary.hidden = true;
        els.deploy.disabled = true;
        els.rollback.disabled = true;
        els.targetSet.disabled = true;
        els.deployNote.textContent = "";
        return;
    }
    els.targetSet.disabled = state.busy;
    // The folder is set once and then rarely touched: keep it folded away while it works.
    els.targetSummary.hidden = false;
    els.targetSummary.className = `chip ${d.target?.valid ? "good" : "warn"}`;
    els.targetSummary.textContent = d.target ? (d.target.valid ? "found" : "not ready") : "not set";
    if (!d.target?.valid) els.targetDetails.open = true;
    if (d.target) {
        fill(els.targetView,
            h("div", {}, h("span", { class: `chip ${d.target.valid ? "good" : "warn"}` }, d.target.valid ? "addon folder ok" : "addon folder not ready")),
            h("div", { class: "path" }, d.target.path),
            h("div", { class: "note" }, d.target.message),
            h("div", { class: "note" }, d.deployed_revision
                ? `Last written revision ${d.deployed_revision}${d.deployed_at ? ` at ${d.deployed_at}` : ""}.`
                : "Nothing has been deployed from Studio yet."),
        );
        if (els.targetPath.value === "" && document.activeElement !== els.targetPath) els.targetPath.value = d.target.path;
    } else {
        fill(els.targetView, h("p", { class: "note" }, "Enter the path to your installed FrameCraft addon."));
    }
    // Deploy publishes the saved, enabled panels. It stays off without a valid folder, and
    // while the preview holds a stream that is running or did not complete.
    /** @type {string | null} */
    let blocked = null;
    if (!d.target?.valid) blocked = "Choose your FrameCraft addon folder to enable deployment.";
    else if (run?.status === "streaming") blocked = "Deploy is off while a stream is running.";
    else if (run?.status === "incomplete" || run?.status === "cancelled") blocked = "Deploy is off: the program in the preview is incomplete and was not saved. Clear the preview or generate again.";
    const enabledCount = state.panels.filter((p) => p.enabled).length;
    const unsaved = previewIsUnsaved(run);
    // Writing zero panels over zero panels does nothing useful and reads as success: refuse it.
    // Deploying zero panels over a deployment that has some (clearing the game) stays allowed.
    if (blocked === null && !unsaved && enabledCount === 0 && !d.pending_changes) {
        blocked = state.panels.length === 0
            ? "Generate or load a panel to deploy it to the game."
            : "Nothing to deploy: every saved panel is disabled. Tick a panel in the library to include it.";
    }
    els.deploy.disabled = blocked !== null || state.busy;
    els.deploy.textContent = unsaved ? "Save and deploy to WoW" : "Deploy to WoW";
    els.rollback.disabled = !d.can_rollback || !d.target?.valid || state.busy;
    els.rollback.textContent = state.confirmRollback ? "Really undo? Click again" : "Undo last deployment";
    const total = enabledCount + (unsaved && !state.currentPanel ? 1 : 0);
    const savedPreview = unsaved && state.currentPanel && state.panels.some((p) => p.id === state.currentPanel?.id);
    els.deployNote.textContent = blocked ?? [
        unsaved
            ? (savedPreview
                ? `Deploy first updates "${state.currentPanel?.title}" in the library with the program in the preview.`
                : `Deploy first saves the preview as a new panel, "${titleForSave()}".`)
            : "",
        `${total} enabled panel${total === 1 ? "" : "s"} ${unsaved || d.pending_changes ? "ready to deploy" : "deployed to disk"}.`,
        run && run.source !== "" && !controller?.canSave && run.status !== "streaming"
            ? "The program in the preview cannot be saved, so it is not included." : "",
    ].filter(Boolean).join(" ");
}

function onSetTarget() {
    const path = els.targetPath.value.trim();
    if (path === "") {
        els.targetPath.focus();
        return;
    }
    els.deployResult.hidden = true;
    void withBusy(els.deployError, async () => {
        state.deployment = await api.deployment.setTarget(path);
    });
}

/** @param {import("./api.js").DeployResult} result @param {string} verb */
function showDeployResult(result, verb) {
    const empty = result.panel_count === 0;
    els.deployResult.classList.toggle("empty", empty);
    fill(els.deployResult,
        h("strong", {}, empty
            ? "No panels were written. After /reload the game will show no FrameCraft panels."
            : result.message || "Written. Type /reload in WoW."),
        h("ul", {},
            h("li", {}, `${verb} revision `, h("code", {}, result.revision)),
            h("li", {}, `${result.panel_count} panel${result.panel_count === 1 ? "" : "s"} written to `, h("span", { class: "path" }, result.target_path)),
        ),
        h("div", { class: "note" }, "Studio wrote the file but cannot confirm that the game loaded it. Switch to WoW and type /reload (when you are out of combat). /framecraft status shows the revision the game has loaded."),
    );
    els.deployResult.hidden = false;
}

function onDeploy() {
    const d = state.deployment;
    if (!d) return;
    els.deployResult.hidden = true;
    state.confirmRollback = false;
    const run = controller?.run ?? null;
    const unsaved = previewIsUnsaved(run);
    void withBusy(els.deployError, async () => {
        try {
            if (unsaved && run) {
                const title = titleForSave();
                const existing = state.currentPanel && state.panels.some((p) => p.id === state.currentPanel?.id);
                const saved = existing && state.currentPanel
                    ? await api.panels.update(state.currentPanel.id, { title, source: run.source, enabled: true, prompt: state.runPrompt })
                    : await api.panels.create({ title, source: run.source, enabled: true, prompt: state.runPrompt });
                state.currentPanel = { id: saved.id, title: saved.title };
                state.titleTouched = false;
                els.saveTitle.value = saved.title;
            }
            showDeployResult(await api.deployment.deploy(d.library_version || state.libraryVersion), "Deployed");
        } finally {
            await afterLibraryChange();
        }
    });
}

function onRollback() {
    if (!state.confirmRollback) {
        state.confirmRollback = true;
        render();
        return;
    }
    state.confirmRollback = false;
    els.deployResult.hidden = true;
    void withBusy(els.deployError, async () => {
        try {
            showDeployResult(await api.deployment.rollback(), "Restored the previous deployment as");
        } finally {
            await afterLibraryChange();
        }
    });
}

// -- mock data strip -----------------------------------------------------------------------------------

function renderMock() {
    if (!preview) return;
    let mock;
    try {
        mock = preview.readMock();
    } catch (error) {
        els.mockLabel.textContent = `Mock data is not available: ${luaErrorMessage(error)}`;
        return;
    }
    els.mockLabel.textContent = `${mock.label}. Change a value to see the panel react; the game uses your character instead.`;
    /** @param {number | null} value @param {string} label @param {(n: number) => void} apply */
    const numberInput = (value, label, apply) => {
        const input = /** @type {HTMLInputElement} */ (h("input", { type: "number", min: 0, step: 1, value: value ?? 0, "aria-label": label }));
        input.addEventListener("input", () => {
            const n = Number(input.value);
            if (input.value !== "" && Number.isFinite(n)) apply(n);
        });
        return input;
    };
    fill(els.mockControls, ...mock.values.map((v) => {
        if (v.topic === "bags") {
            const used = numberInput(v.a, "Used bag slots", () => poke());
            const total = numberInput(v.b, "Total bag slots", () => poke());
            const poke = () => preview?.poke("bags", null, Number(used.value), Number(total.value));
            return h("label", {}, `${v.name} (used / total)`, h("span", { class: "mock-pair" }, used, "/", total));
        }
        const label = v.topic === "item" ? `${v.name || "Item"} (item ${v.arg}) count` : v.name;
        return h("label", {}, label, numberInput(v.a, label, (n) => preview?.poke(v.topic, v.arg, n)));
    }));
}

// -- events ---------------------------------------------------------------------------------------------

// Move the existing surface so expanding preserves the stream and interactive widgets.
els.expand.addEventListener("click", () => {
    if (els.expanded.open) return els.expanded.close();
    els.expanded.append(els.previewCard);
    els.expand.title = "Restore preview";
    els.expand.setAttribute("aria-label", els.expand.title);
    els.expanded.showModal();
});
els.expanded.addEventListener("close", () => {
    els.expanded.before(els.previewCard);
    els.expand.title = "Expand preview";
    els.expand.setAttribute("aria-label", els.expand.title);
    els.expand.focus({ preventScroll: true });
});

els.generate.addEventListener("click", () => void onGenerate());
els.model.addEventListener("change", showModelTitle);
els.cancel.addEventListener("click", onCancel);
els.discard.addEventListener("click", onDiscard);
els.prompt.addEventListener("keydown", (e) => {
    if (e.key === "Enter" && (e.ctrlKey || e.metaKey)) void onGenerate();
});
els.saveTitle.addEventListener("input", () => {
    state.titleTouched = true;
    render();
});
els.saveNew.addEventListener("click", () => onSave(true));
els.saveUpdate.addEventListener("click", () => onSave(false));
els.targetSet.addEventListener("click", onSetTarget);
els.deploy.addEventListener("click", onDeploy);
els.rollback.addEventListener("click", onRollback);
els.mockReset.addEventListener("click", () => {
    preview?.resetMock();
    renderMock();
});

boot().catch((error) => {
    banner(`Studio failed to start: ${error instanceof Error ? error.message : String(error)}`);
    renderChips(chips);
});
