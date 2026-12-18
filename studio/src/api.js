// @ts-check
// JSON calls to the local FrameCraft service (docs/contracts.md section 7). Mutating requests
// carry the CSRF token from GET /api/session. No model key ever passes through here: the page
// only names a model id from GET /api/models.

/**
 * @typedef {object} Panel
 * @property {string} id
 * @property {string} title
 * @property {string} source
 * @property {boolean} enabled
 * @property {string} created_at
 * @property {string} updated_at
 * @property {"draft" | "deployed" | "modified"} status
 * @property {string} [prompt]   the description the panel was generated from ("" when unknown)
 */

/**
 * @typedef {object} DeploymentStatus
 * @property {{ path: string, valid: boolean, message: string } | null} target
 * @property {string | null} deployed_revision
 * @property {string | null} deployed_at
 * @property {boolean} pending_changes
 * @property {boolean} can_rollback
 * @property {string} library_version
 */

/**
 * @typedef {object} DeployResult
 * @property {string} revision
 * @property {string} target_path
 * @property {number} panel_count
 * @property {string} message
 */

/** An error answer from the service: `{"error": {"code", "message", "details"}}`. */
export class ApiError extends Error {
    /**
     * @param {number} status
     * @param {string} code
     * @param {string} message
     * @param {any} [details]
     */
    constructor(status, code, message, details) {
        super(message);
        this.name = "ApiError";
        this.status = status;
        this.code = code;
        this.details = details ?? null;
    }
}

/**
 * Turn the `details` of a service error into lines for the user. Understands the shapes the
 * service sends: validation diagnostics of one panel, a list of failed panels, and request
 * field errors.
 * @param {any} details
 * @returns {string[]}
 */
export function describeDetails(details) {
    /** @type {string[]} */
    const lines = [];
    const diagnostics = (/** @type {any} */ d, prefix = "") => {
        for (const e of Array.isArray(d?.errors) ? d.errors : []) {
            const where = [e?.statementId, e?.line != null ? `line ${e.line}` : null].filter(Boolean).join(", ");
            lines.push(`${prefix}${e?.code ?? "error"}: ${e?.message ?? ""}${where ? ` (${where})` : ""}`);
        }
        if (Array.isArray(d?.unresolved) && d.unresolved.length > 0) {
            lines.push(`${prefix}unresolved names: ${d.unresolved.join(", ")}`);
        }
        if (d?.incomplete === true) lines.push(`${prefix}the program is incomplete`);
    };
    if (Array.isArray(details)) {
        for (const item of details) {
            const loc = Array.isArray(item?.loc) ? item.loc.join(".") : "";
            lines.push(`${loc ? `${loc}: ` : ""}${item?.message ?? item?.msg ?? JSON.stringify(item)}`);
        }
    } else if (details && typeof details === "object") {
        if (Array.isArray(details.panels)) {
            for (const panel of details.panels) diagnostics(panel, `"${panel?.title ?? panel?.id ?? "panel"}": `);
        }
        diagnostics(details);
        for (const key of ["path", "reason", "expected", "actual"]) {
            if (typeof details[key] === "string") lines.push(`${key}: ${details[key]}`);
        }
    }
    return lines;
}

/**
 * @param {typeof fetch} [fetchImpl]
 */
export function createApi(fetchImpl) {
    const doFetch = fetchImpl ?? ((input, init) => fetch(input, init));
    let csrfToken = "";

    /**
     * @param {string} method
     * @param {string} path
     * @param {any} [body]
     * @param {boolean} [retried]
     * @returns {Promise<any>}
     */
    async function request(method, path, body, retried = false) {
        /** @type {Record<string, string>} */
        const headers = { Accept: "application/json" };
        const mutating = method !== "GET";
        if (mutating) {
            if (!csrfToken) await session();
            headers["X-FrameCraft-Token"] = csrfToken;
        }
        if (body !== undefined) headers["Content-Type"] = "application/json";
        /** @type {Response} */
        let response;
        try {
            response = await doFetch(path, {
                method,
                headers,
                body: body === undefined ? undefined : JSON.stringify(body),
                cache: "no-store",
            });
        } catch {
            throw new ApiError(0, "unreachable", "Could not reach the FrameCraft service. Is it still running?");
        }
        if (response.status === 204) return null;
        /** @type {any} */
        let data = null;
        try {
            data = await response.json();
        } catch {
            // an empty or non-JSON body
        }
        if (response.ok) return data;
        const code = String(data?.error?.code ?? `http_${response.status}`);
        // The token is minted per service process: after a restart, fetch it again once.
        if (mutating && response.status === 403 && code === "csrf_failed" && !retried) {
            csrfToken = "";
            return request(method, path, body, true);
        }
        throw new ApiError(
            response.status,
            code,
            String(data?.error?.message ?? `The service answered ${response.status}.`),
            data?.error?.details,
        );
    }

    async function session() {
        const data = await request("GET", "/api/session");
        csrfToken = String(data?.csrf_token ?? "");
        return csrfToken;
    }

    return {
        session,
        /** The current CSRF token (for the streaming request). */
        token: async () => csrfToken || session(),
        /** @returns {Promise<{ status: string, generation: boolean, lua: boolean, mock?: boolean }>} */
        health: () => request("GET", "/health"),
        /** @returns {Promise<{ id?: string, version?: string, root?: string, lua_files: string[] }>} */
        library: () => request("GET", "/api/library"),
        /** @returns {Promise<{ models: { id: string, label: string }[], default: string | null }>} */
        models: () => request("GET", "/api/models"),
        /** @returns {Promise<{ examples: { name: string, title: string, source: string }[] }>} */
        examples: () => request("GET", "/api/examples"),
        panels: {
            /** @returns {Promise<Panel[]>} */
            list: async () => (await request("GET", "/api/panels")).panels ?? [],
            /** @returns {Promise<Panel>} */
            create: (/** @type {{ title: string, source: string, enabled: boolean, prompt?: string }} */ body) => request("POST", "/api/panels", body),
            /** @returns {Promise<Panel>} */
            update: (/** @type {string} */ id, /** @type {{ title?: string, source?: string, enabled?: boolean, prompt?: string }} */ body) =>
                request("PUT", `/api/panels/${encodeURIComponent(id)}`, body),
            remove: (/** @type {string} */ id) => request("DELETE", `/api/panels/${encodeURIComponent(id)}`),
        },
        deployment: {
            /** @returns {Promise<DeploymentStatus>} */
            status: () => request("GET", "/api/deployment"),
            /** @returns {Promise<DeploymentStatus>} */
            setTarget: (/** @type {string} */ path) => request("POST", "/api/deployment/target", { path }),
            /** @returns {Promise<DeployResult>} */
            deploy: (/** @type {string} */ expectedLibraryVersion) =>
                request("POST", "/api/deployment", { expected_library_version: expectedLibraryVersion }),
            /** @returns {Promise<DeployResult>} */
            rollback: () => request("POST", "/api/deployment/rollback"),
        },
        /** Fetch a text file (a Lua source). */
        text: async (/** @type {string} */ path) => {
            const response = await doFetch(path, { cache: "no-store" });
            if (!response.ok) throw new ApiError(response.status, "not_found", `Could not load ${path} (${response.status}).`);
            return response.text();
        },
    };
}

/** @typedef {ReturnType<typeof createApi>} Api */
