// @ts-check
// Transport for POST /api/generate: server-sent events over fetch + ReadableStream.
// Nothing here looks inside the OpenUI Lang text; deltas are passed on as they are.

/**
 * @typedef {{ event: string, data: string }} SSEEvent
 */

/**
 * Incremental parser for the text/event-stream format. Network chunks may end anywhere:
 * inside a line, between "\r" and "\n", or inside a multi-byte character (decode with a
 * streaming TextDecoder before feeding).
 */
export class SSEParser {
    /** @param {(event: SSEEvent) => void} onEvent */
    constructor(onEvent) {
        this.onEvent = onEvent;
        this.line = "";
        this.event = "";
        /** @type {string[]} */
        this.data = [];
        this.skipLF = false;
        this.started = false;
    }

    /** @param {string} text */
    feed(text) {
        if (!this.started && text.length > 0) {
            this.started = true;
            if (text.charCodeAt(0) === 0xfeff) text = text.slice(1);
        }
        let start = 0;
        for (let i = 0; i < text.length; i++) {
            const ch = text.charCodeAt(i);
            if (this.skipLF) {
                this.skipLF = false;
                if (ch === 10) {
                    start = i + 1;
                    continue;
                }
            }
            if (ch === 10 || ch === 13) {
                this.line += text.slice(start, i);
                start = i + 1;
                this.skipLF = ch === 13;
                this.endLine();
            }
        }
        this.line += text.slice(start);
    }

    endLine() {
        const line = this.line;
        this.line = "";
        if (line === "") {
            if (this.data.length > 0) {
                this.onEvent({ event: this.event || "message", data: this.data.join("\n") });
            }
            this.event = "";
            this.data = [];
            return;
        }
        if (line.startsWith(":")) return;
        const colon = line.indexOf(":");
        const field = colon === -1 ? line : line.slice(0, colon);
        let value = colon === -1 ? "" : line.slice(colon + 1);
        if (value.startsWith(" ")) value = value.slice(1);
        if (field === "event") this.event = value;
        else if (field === "data") this.data.push(value);
    }
}

/**
 * Puts deltas in `seq` order and hands each text on exactly once. `seq` counts from 0
 * (src/framecraft/stream.py). A repeated seq is dropped, a later one waits for the gap.
 */
export class DeltaSequencer {
    /** @param {(text: string, seq: number) => void} onText */
    constructor(onText) {
        this.onText = onText;
        this.next = 0;
        /** @type {Map<number, string>} */
        this.waiting = new Map();
        this.duplicates = 0;
    }

    /**
     * @param {number} seq
     * @param {string} text
     */
    push(seq, text) {
        if (!Number.isInteger(seq) || seq < this.next || this.waiting.has(seq)) {
            this.duplicates += 1;
            return;
        }
        this.waiting.set(seq, text);
        while (this.waiting.has(this.next)) {
            const ready = /** @type {string} */ (this.waiting.get(this.next));
            this.waiting.delete(this.next);
            const seqNow = this.next;
            this.next += 1;
            this.onText(ready, seqNow);
        }
    }

    /** True when a delta is still waiting for an earlier one that never came. */
    get hasGap() {
        return this.waiting.size > 0;
    }
}

/**
 * How a generation stream ended.
 *  - done:      the server sent `done`; the text is complete.
 *  - error:     the server sent `error` (code and a message that is safe to show).
 *  - http:      the request was refused before a stream started (4xx/5xx with an error body).
 *  - transport: the connection broke, or the stream stopped without `done`. The text so far
 *               is incomplete.
 *  - aborted:   the user cancelled.
 * @typedef {object} StreamOutcome
 * @property {"done" | "error" | "http" | "transport" | "aborted"} status
 * @property {string} [code]
 * @property {string} [message]
 * @property {any} [details]
 * @property {any} [done]     payload of the `done` event
 * @property {number} deltas  number of deltas handed on
 */

/**
 * @typedef {object} StreamHandlers
 * @property {(data: { request_id?: string, library_version?: string, model_id?: string }) => void} [onStart]
 * @property {(text: string, seq: number) => void} onDelta
 */

/**
 * POST a generation request and consume its event stream.
 * @param {object} options
 * @param {typeof fetch} [options.fetch]
 * @param {string} [options.url]
 * @param {{ prompt: string, existing_source: string | null, model_id: string | null }} options.body
 * @param {string} options.csrfToken
 * @param {AbortSignal} [options.signal]
 * @param {StreamHandlers} options.handlers
 * @returns {Promise<StreamOutcome>}
 */
export async function streamGenerate({ fetch: fetchImpl = fetch, url = "/api/generate", body, csrfToken, signal, handlers }) {
    let deltas = 0;
    const sequencer = new DeltaSequencer((text, seq) => {
        deltas += 1;
        handlers.onDelta(text, seq);
    });
    /** @type {StreamOutcome | null} */
    let outcome = null;
    const parser = new SSEParser(({ event, data }) => {
        if (outcome) return; // nothing counts after done or error
        /** @type {any} */
        let payload;
        try {
            payload = JSON.parse(data);
        } catch {
            outcome = { status: "transport", message: "The stream contained an unreadable event.", deltas };
            return;
        }
        if (event === "start") {
            handlers.onStart?.(payload ?? {});
        } else if (event === "delta") {
            if (payload && typeof payload.text === "string") sequencer.push(payload.seq, payload.text);
        } else if (event === "done") {
            outcome = sequencer.hasGap
                ? { status: "transport", message: "Part of the stream never arrived.", deltas }
                : { status: "done", done: payload, deltas };
        } else if (event === "error") {
            outcome = {
                status: "error",
                code: String(payload?.code ?? "error"),
                message: String(payload?.message ?? "Generation failed."),
                deltas,
            };
        }
    });

    const aborted = () => signal?.aborted === true;
    /** @type {Response} */
    let response;
    try {
        response = await fetchImpl(url, {
            method: "POST",
            headers: {
                "Content-Type": "application/json",
                Accept: "text/event-stream",
                "X-FrameCraft-Token": csrfToken,
            },
            body: JSON.stringify(body),
            signal,
            cache: "no-store",
        });
    } catch (error) {
        if (aborted()) return { status: "aborted", deltas };
        return { status: "transport", message: "Could not reach the FrameCraft service.", deltas };
    }
    if (!response.ok) {
        /** @type {any} */
        let envelope = null;
        try {
            envelope = await response.json();
        } catch {
            // not JSON: fall through to the generic message
        }
        return {
            status: "http",
            code: String(envelope?.error?.code ?? `http_${response.status}`),
            message: String(envelope?.error?.message ?? `The service answered ${response.status}.`),
            details: envelope?.error?.details,
            deltas,
        };
    }
    if (!response.body) {
        return { status: "transport", message: "The service sent no stream.", deltas };
    }

    const reader = response.body.getReader();
    const decoder = new TextDecoder("utf-8");
    // Cancel must end the read at once, also when the model is silent and no bytes arrive.
    const onAbort = () => void reader.cancel().catch(() => undefined);
    signal?.addEventListener("abort", onAbort, { once: true });
    try {
        while (!outcome) {
            const { value, done } = await reader.read();
            if (done) break;
            parser.feed(decoder.decode(value, { stream: true }));
        }
        if (!outcome) parser.feed(decoder.decode());
    } catch (error) {
        if (aborted()) return { status: "aborted", deltas };
        return { status: "transport", message: "The connection was lost while streaming.", deltas };
    } finally {
        signal?.removeEventListener("abort", onAbort);
        reader.cancel().catch(() => undefined);
    }
    if (aborted() && !outcome) return { status: "aborted", deltas };
    const final = /** @type {StreamOutcome | null} */ (outcome);
    if (final) return { ...final, deltas };
    return { status: "transport", message: "The stream stopped before it was complete.", deltas };
}
