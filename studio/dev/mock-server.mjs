// DEV MOCK of the FrameCraft service. NOT the real service and never used in production.
//
//   node dev/mock-server.mjs [--port 8766] [--no-generation] [--stub-openui]
//
// It answers the same paths with the same shapes as src/framecraft/api.py (docs/contracts.md
// section 7) so the Studio page can be developed without Python or a model key:
//   - serves studio/ at "/" and the shared Lua tree (../lua) at "/lua/", with the same
//     shadowing as the real service (studio/lua is NOT reachable over HTTP);
//   - POST /api/generate streams a CANNED program in small delayed chunks. No model is
//     called. Prompt keywords trigger failure modes:  #drop  (connection cut mid-stream),
//     #error (server error event), #invalid (a program with mistakes), #slow (long pauses);
//   - panels and deployment live in memory and nothing is written to disk. "Validation" is a
//     crude text check, the real service runs the Lua validator.
// GET /health carries "mock": true, and the page shows a DEV MOCK badge when it sees that.
import { createServer } from "node:http";
import { randomUUID } from "node:crypto";
import { existsSync, readFileSync, readdirSync, statSync } from "node:fs";
import { dirname, extname, join, normalize, sep } from "node:path";
import { fileURLToPath } from "node:url";

import { renderStudioLua } from "../scripts/sync-lua.mjs";

const studioDir = dirname(dirname(fileURLToPath(import.meta.url)));
const repoDir = dirname(studioDir);
const args = process.argv.slice(2);
const flag = (name) => args.includes(name);
const option = (name, fallback) => (args.includes(name) ? args[args.indexOf(name) + 1] : fallback);
const port = Number(option("--port", process.env.FRAMECRAFT_MOCK_PORT ?? "8766"));
const generationOn = !flag("--no-generation");
const stubOpenUI = flag("--stub-openui");

const TOKEN = randomUUID();
const LIBRARY_VERSION = "2.3.0";
const TYPES = {
    ".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8",
    ".mjs": "text/javascript; charset=utf-8", ".css": "text/css; charset=utf-8",
    ".wasm": "application/wasm", ".lua": "text/plain; charset=utf-8", ".json": "application/json",
    ".txt": "text/plain; charset=utf-8", ".svg": "image/svg+xml", ".md": "text/plain; charset=utf-8",
};

const CANNED = `root = Panel("Gathering dashboard", [overview, materials, goals], 320)
overview = Row([gold, bagSpace])
gold = Text("Gold: " + @Money(money.copper), 12, "gold")
bagSpace = ProgressBar("Bags", bags.used, bags.total)
materials = Column([heading, tracked])
heading = Text("Materials", 16)
tracked = Column(@Each(items.rows, "i", ProgressBar(i.name, i.count, 50, i.count >= 50 ? "green" : "blue", i.icon)))
goals = Checklist("Tonight", ["Visit trainer", "Gather materials", "Check mail"])
money = Query("money", {}, {copper: 0})
bags = Query("bags", {}, {used: 0, free: 0, total: 1, rows: []})
items = Query("items", {itemIds: [3858, 7912]}, {rows: []})
`;
const CANNED_EDIT = `root = Panel("Gathering dashboard", [overview, materials, goals, note], 320)
overview = Row([gold, bagSpace])
gold = Text("Gold: " + @Money(money.copper), 12, "gold")
bagSpace = ProgressBar("Bags", bags.used, bags.total)
materials = Column([heading, tracked])
heading = Text("Materials", 16)
tracked = Column(@Each(items.rows, "i", ProgressBar(i.name, i.count, 50, i.count >= 50 ? "green" : "blue", i.icon)))
goals = Checklist("Tonight", ["Visit trainer", "Gather materials", "Check mail", "Sell ore"])
note = Text("Edited by the dev mock: one more goal and this note.", 11, "gray")
money = Query("money", {}, {copper: 0})
bags = Query("bags", {}, {used: 0, free: 0, total: 1, rows: []})
items = Query("items", {itemIds: [3858, 7912]}, {rows: []})
`;
const CANNED_INVALID = `root = Panel("Broken on purpose", [title, bar, ghost], 320)
title = Text("This program has mistakes", 14, "gold")
bar = ProgressBar("No maximum", 3)
extra = Sparkles("not a component")
`;

// -- in-memory panel library and deployment -------------------------------------------------

/** @type {Map<string, any>} */
const panels = new Map();
/** What the "addon folder" holds: null or { revision, panels: [{id, title, source}] }. */
let deployed = null;
let previous = null;
let deployedAt = null;
let target = null;

const now = () => new Date().toISOString().replace(/\.\d+Z$/, "Z");
const snapshot = () =>
    [...panels.values()].filter((p) => p.enabled).map((p) => ({ id: p.id, title: p.title, source: p.source }));

function statusOf(panel) {
    const live = deployed?.panels.find((p) => p.id === panel.id);
    if (!live) return "draft";
    return live.source === panel.source && live.title === panel.title ? "deployed" : "modified";
}
const view = (panel) => ({ ...panel, status: statusOf(panel) });

function pendingChanges() {
    return JSON.stringify(snapshot()) !== JSON.stringify(deployed?.panels ?? []);
}

function deploymentStatus() {
    return {
        target, deployed_revision: deployed?.revision ?? null, deployed_at: deployedAt,
        pending_changes: pendingChanges(), can_rollback: previous !== null, library_version: LIBRARY_VERSION,
    };
}

/** A crude stand-in for the Lua validator: enough to exercise the 422 path in the page. */
function mockValidate(source) {
    const errors = [];
    if (!/^\s*root\s*=/m.test(source)) {
        errors.push({ source: "mock", code: "missing-root", message: "The program has no root statement." });
    }
    if (/Sparkles\(/.test(source)) {
        errors.push({ source: "mock", code: "unknown-component", statementId: "extra", component: "Sparkles", message: "Sparkles is not a component of this library.", line: 4 });
    }
    const quotes = (source.match(/(?<!\\)"/g) ?? []).length;
    return { errors, unresolved: /\bghost\b/.test(source) ? ["ghost"] : [], orphans: [], incomplete: quotes % 2 === 1 };
}
const invalid = (report) => report.errors.length > 0 || report.unresolved.length > 0 || report.incomplete;

class HttpError extends Error {
    constructor(status, code, message, details = null) {
        super(message);
        this.status = status;
        this.code = code;
        this.details = details;
    }
}

function checkTitle(title) {
    if (typeof title !== "string" || title.trim() === "" || title.length > 80) {
        throw new HttpError(422, "invalid_panel", "A panel needs a title of 1 to 80 characters.");
    }
    return title.trim();
}

function checkSource(title, source) {
    if (typeof source !== "string") throw new HttpError(422, "invalid_request", "The request body does not have the expected fields.", [{ loc: ["body", "source"], type: "string_type", message: "Input should be a valid string" }]);
    const report = mockValidate(source);
    if (invalid(report)) throw new HttpError(422, "invalid_source", `"${title}" is not a valid panel definition.`, report);
}

// -- helpers ----------------------------------------------------------------------------------

function send(res, status, body, headers = {}) {
    const text = body === null ? "" : JSON.stringify(body);
    res.writeHead(status, { "Content-Type": "application/json", "Cache-Control": "no-store", ...headers });
    res.end(text);
}
const fail = (res, error) =>
    send(res, error.status ?? 500, { error: { code: error.code ?? "internal_error", message: error.message, details: error.details ?? null } });

function readBody(req) {
    return new Promise((resolve, reject) => {
        let data = "";
        req.setEncoding("utf8");
        req.on("data", (chunk) => {
            data += chunk;
            if (data.length > 1024 * 1024) reject(new HttpError(413, "payload_too_large", "The request body is too large."));
        });
        req.on("end", () => {
            if (data === "") return resolve({});
            try {
                resolve(JSON.parse(data));
            } catch {
                reject(new HttpError(422, "invalid_request", "The request body is not valid."));
            }
        });
        req.on("error", reject);
    });
}

function fileList(dir) {
    const listing = join(dir, "files.txt");
    if (!existsSync(listing)) return [];
    return readFileSync(listing, "utf8").split(/\r?\n/).map((l) => l.split("#", 1)[0].trim()).filter(Boolean);
}

function luaFiles() {
    const urls = [];
    if (stubOpenUI) urls.push("/test/fixtures/stub_openui.lua");
    else for (const name of fileList(join(repoDir, "lua", "openui"))) urls.push(`/lua/openui/${name}`);
    if (existsSync(join(repoDir, "lua", "generated", "Library.lua"))) urls.push("/lua/generated/Library.lua");
    for (const name of fileList(join(repoDir, "lua", "framecraft"))) urls.push(`/lua/framecraft/${name}`);
    return urls;
}

function examples() {
    const dir = join(repoDir, "examples");
    if (!existsSync(dir)) return [];
    return readdirSync(dir).filter((n) => n.endsWith(".oui")).sort().map((file) => {
        const source = readFileSync(join(dir, file), "utf8");
        const title = /^\s*root\s*=\s*\w+\(\s*"((?:[^"\\\n]|\\.)*)"/m.exec(source)?.[1];
        return { name: file.replace(/\.oui$/, ""), title: title ?? file, source };
    });
}

function serveFile(res, root, relative) {
    const full = normalize(join(root, relative));
    if (full !== root && !full.startsWith(root + sep)) return fail(res, new HttpError(404, "not_found", "Not found."));
    let path = full;
    if (existsSync(path) && statSync(path).isDirectory()) path = join(path, "index.html");
    if (!existsSync(path) || !statSync(path).isFile()) return fail(res, new HttpError(404, "not_found", "Not found."));
    res.writeHead(200, { "Content-Type": TYPES[extname(path)] ?? "application/octet-stream", "Cache-Control": "no-cache" });
    res.end(readFileSync(path));
}

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function generate(req, res, body) {
    if (!generationOn) throw new HttpError(503, "generation_unavailable", "No model is configured (dev mock started with --no-generation).");
    const prompt = typeof body.prompt === "string" ? body.prompt : "";
    if (prompt.trim() === "") throw new HttpError(400, "empty_prompt", "Describe the panel you want.");
    const program = prompt.includes("#invalid") ? CANNED_INVALID : typeof body.existing_source === "string" && body.existing_source ? CANNED_EDIT : CANNED;
    const requestId = randomUUID();
    res.writeHead(200, { "Content-Type": "text/event-stream", "Cache-Control": "no-cache, no-store, no-transform", "X-Accel-Buffering": "no" });
    let open = true;
    res.on("close", () => (open = false));
    const event = (name, data) => res.write(`event: ${name}\ndata: ${JSON.stringify(data)}\n\n`);
    event("start", { request_id: requestId, library_version: LIBRARY_VERSION, model_id: "dev-mock-canned" });
    await sleep(350); // a model's time to first token
    // Token-sized pieces that ignore line and word boundaries.
    const pieces = program.match(/[\s\S]{1,7}/gu) ?? [];
    const dropAt = prompt.includes("#drop") ? Math.floor(pieces.length * 0.55) : -1;
    const errorAt = prompt.includes("#error") ? Math.floor(pieces.length * 0.4) : -1;
    const pause = prompt.includes("#slow") ? 220 : 45;
    for (let seq = 0; seq < pieces.length && open; seq++) {
        if (seq === dropAt) return void res.destroy(); // the connection just dies: no done event
        if (seq === errorAt) {
            event("error", { code: "provider_error", message: "The model stopped answering (dev mock, #error)." });
            return void res.end();
        }
        event("delta", { seq, text: pieces[seq] });
        await sleep(pause);
    }
    if (open) {
        event("done", { request_id: requestId, timings: { total_ms: 350 + pieces.length * pause } });
        res.end();
    }
}

// -- routes -----------------------------------------------------------------------------------

async function api(req, res, path) {
    const method = req.method ?? "GET";
    if (method !== "GET" && method !== "HEAD") {
        if (req.headers["x-framecraft-token"] !== TOKEN) {
            throw new HttpError(403, "csrf_failed", "Missing or wrong X-FrameCraft-Token header. Get the token from GET /api/session.");
        }
    }
    const body = method === "POST" || method === "PUT" ? await readBody(req) : {};
    const route = `${method} ${path}`;
    const panelMatch = /^\/api\/panels\/([^/]+)$/.exec(path);

    if (route === "GET /health") return send(res, 200, { status: "ok", generation: generationOn, lua: true, mock: true });
    if (route === "GET /api/session") return send(res, 200, { csrf_token: TOKEN });
    if (route === "GET /api/library") {
        const spec = JSON.parse(readFileSync(join(repoDir, "library", "library-spec.json"), "utf8"));
        return send(res, 200, { ...spec, lua_files: luaFiles() });
    }
    if (route === "GET /api/models") {
        return send(res, 200, generationOn
            ? { models: [{ id: "dev-mock-canned", label: "Dev mock (canned program, no model)" }], default: "dev-mock-canned" }
            : { models: [], default: null });
    }
    if (route === "GET /api/examples") return send(res, 200, { examples: examples() });
    if (route === "POST /api/generate") return generate(req, res, body);

    if (route === "GET /api/panels") return send(res, 200, { panels: [...panels.values()].map(view) });
    if (route === "POST /api/panels") {
        if (panels.size >= 20) throw new HttpError(409, "panel_limit", "The panel library is full (20 panels).");
        const title = checkTitle(body.title);
        checkSource(title, body.source);
        const prompt = typeof body.prompt === "string" ? body.prompt.trim() : "";
        const panel = { id: randomUUID(), title, source: body.source, enabled: body.enabled !== false, created_at: now(), updated_at: now(), prompt };
        panels.set(panel.id, panel);
        return send(res, 201, view(panel));
    }
    if (panelMatch) {
        const panel = panels.get(decodeURIComponent(panelMatch[1]));
        if (!panel) throw new HttpError(404, "panel_not_found", "No such panel.");
        if (method === "GET") return send(res, 200, view(panel));
        if (method === "PUT") {
            const title = body.title !== undefined && body.title !== null ? checkTitle(body.title) : panel.title;
            if (body.source !== undefined && body.source !== null) checkSource(title, body.source);
            const prompt = typeof body.prompt === "string" ? body.prompt.trim() : panel.prompt;
            Object.assign(panel, { title, source: body.source ?? panel.source, enabled: typeof body.enabled === "boolean" ? body.enabled : panel.enabled, updated_at: now(), prompt });
            return send(res, 200, view(panel));
        }
        if (method === "DELETE") {
            panels.delete(panel.id);
            res.writeHead(204, { "Cache-Control": "no-store" });
            return void res.end();
        }
    }

    if (route === "GET /api/deployment") return send(res, 200, deploymentStatus());
    if (route === "POST /api/deployment/target") {
        const path = typeof body.path === "string" ? body.path.trim() : "";
        if (path === "") throw new HttpError(422, "invalid_request", "The request body does not have the expected fields.", [{ loc: ["body", "path"], type: "string_too_short", message: "String should have at least 1 character" }]);
        // The mock accepts any folder named FrameCraft. The real service checks the .toc and Generated.lua.
        if (!/[\\/]FrameCraft[\\/]?$/.test(path)) {
            throw new HttpError(422, "target_invalid", "That folder is not a FrameCraft addon folder (the folder must be named FrameCraft).", { path });
        }
        target = { path, valid: true, message: "FrameCraft addon folder (dev mock: nothing is checked or written)." };
        return send(res, 200, deploymentStatus());
    }
    if (route === "POST /api/deployment") {
        if (!target) throw new HttpError(409, "target_not_configured", "Choose the FrameCraft addon folder first.");
        if (body.expected_library_version !== LIBRARY_VERSION) {
            throw new HttpError(409, "library_version_mismatch", "Studio and the service disagree about the library version. Reload the page.", { expected: String(body.expected_library_version), actual: LIBRARY_VERSION });
        }
        const failures = snapshot().map((p) => ({ id: p.id, title: p.title, ...mockValidate(p.source) })).filter(invalid);
        if (failures.length > 0) {
            throw new HttpError(422, "invalid_panels", `Nothing was written: ${failures.length} panel(s) did not pass validation.`, { panels: failures });
        }
        previous = deployed ?? { revision: null, panels: [] };
        deployed = { revision: `${now().replace(/[-:]/g, "")}-${randomUUID().slice(0, 8)}`, panels: snapshot() };
        deployedAt = now();
        return send(res, 200, { revision: deployed.revision, target_path: `${target.path.replace(/[\\/]$/, "")}\\Generated.lua`, panel_count: deployed.panels.length, message: "Written. Type /reload in WoW." });
    }
    if (route === "POST /api/deployment/rollback") {
        if (!target) throw new HttpError(409, "target_not_configured", "Choose the FrameCraft addon folder first.");
        if (!previous) throw new HttpError(409, "nothing_to_rollback", "There is no earlier deployment to go back to.");
        deployed = { revision: `${now().replace(/[-:]/g, "")}-${randomUUID().slice(0, 8)}`, panels: previous.panels };
        previous = null;
        deployedAt = now();
        return send(res, 200, { revision: deployed.revision, target_path: `${target.path.replace(/[\\/]$/, "")}\\Generated.lua`, panel_count: deployed.panels.length, message: "Written. Type /reload in WoW." });
    }
    throw new HttpError(404, "not_found", "No such API endpoint.");
}

const server = createServer((req, res) => {
    const url = new URL(req.url ?? "/", "http://localhost");
    const path = decodeURIComponent(url.pathname);
    Promise.resolve()
        .then(() => {
            if (path === "/health" || path.startsWith("/api/")) return api(req, res, path);
            if (req.method !== "GET" && req.method !== "HEAD") throw new HttpError(405, "method_not_allowed", "Method not allowed.");
            // Same shadowing as the real service: "/lua/" is the shared tree, never studio/lua.
            if (path.startsWith("/lua/")) return serveFile(res, join(repoDir, "lua"), path.slice(5));
            // Always fresh in development; the checked-in copy is verified by `npm test`.
            if (path === "/src/generated/studio-lua.js") {
                res.writeHead(200, { "Content-Type": TYPES[".js"], "Cache-Control": "no-store" });
                return void res.end(renderStudioLua());
            }
            return serveFile(res, studioDir, path.slice(1));
        })
        .catch((error) => {
            if (res.headersSent) return void res.destroy();
            if (!(error instanceof HttpError)) console.error(error);
            fail(res, error);
        });
});

server.listen(port, "127.0.0.1", () => {
    console.log(`FrameCraft DEV MOCK server (not the real service) on http://127.0.0.1:${port}`);
    console.log(`  generation: ${generationOn ? "canned program stream (no model)" : "off (--no-generation)"}`);
    if (stubOpenUI) console.log("  OpenUI runtime: TEST STUB (test/fixtures/stub_openui.lua), not lua/openui");
});
