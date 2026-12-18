// Transport: the SSE parser, delta ordering and the fetch + ReadableStream consumer.
import assert from "node:assert/strict";
import { test } from "node:test";

import { DeltaSequencer, SSEParser, streamGenerate } from "../src/sse.js";

const encoder = new TextEncoder();

/** The framing src/framecraft/stream.py uses. */
const frame = (name, data) => `event: ${name}\ndata: ${JSON.stringify(data)}\n\n`;

function parseAll(pieces) {
    const events = [];
    const parser = new SSEParser((event) => events.push(event));
    for (const piece of pieces) parser.feed(piece);
    return events;
}

const STREAM =
    frame("start", { request_id: "r1", library_version: "1.0.0", model_id: "m" }) +
    frame("delta", { seq: 0, text: 'root = Panel("Héllo → 世界 🎉", [a])\n' }) +
    frame("delta", { seq: 1, text: 'a = Text("line\\nbreak")\n' }) +
    frame("done", { request_id: "r1" });

test("parses the service framing", () => {
    const events = parseAll([STREAM]);
    assert.deepEqual(events.map((e) => e.event), ["start", "delta", "delta", "done"]);
    assert.deepEqual(JSON.parse(events[1].data), { seq: 0, text: 'root = Panel("Héllo → 世界 🎉", [a])\n' });
});

test("the result is the same for every possible split into two network chunks", () => {
    const whole = parseAll([STREAM]);
    for (let cut = 0; cut <= STREAM.length; cut++) {
        assert.deepEqual(parseAll([STREAM.slice(0, cut), STREAM.slice(cut)]), whole, `cut at ${cut}`);
    }
});

test("the result is the same fed one character at a time", () => {
    assert.deepEqual(parseAll(Array.from(STREAM)), parseAll([STREAM]));
});

test("CRLF and lone CR line ends, also when a chunk ends between CR and LF", () => {
    const crlf = STREAM.replaceAll("\n", "\r\n");
    const whole = parseAll([STREAM]);
    assert.deepEqual(parseAll([crlf]), whole);
    assert.deepEqual(parseAll([STREAM.replaceAll("\n", "\r")]), whole);
    for (let cut = 0; cut <= crlf.length; cut++) {
        assert.deepEqual(parseAll([crlf.slice(0, cut), crlf.slice(cut)]), whole, `cut at ${cut}`);
    }
});

test("comments, unknown fields, a BOM, multi-line data and missing space after the colon", () => {
    const events = parseAll([
        "\uFEFF: keep-alive\n\nretry: 100\nid: 7\nevent:note\ndata:one\ndata: two\n\ndata: plain\n\n: only a comment\n\nevent: empty\n\n",
    ]);
    assert.deepEqual(events, [
        { event: "note", data: "one\ntwo" },
        { event: "message", data: "plain" },
    ]);
});

test("an event without its closing blank line is not delivered", () => {
    assert.deepEqual(parseAll(['event: delta\ndata: {"seq":0,"text":"x"}\n']), []);
});

test("DeltaSequencer hands each seq on once, in order", () => {
    const out = [];
    const sequencer = new DeltaSequencer((text, seq) => out.push([seq, text]));
    sequencer.push(0, "a");
    sequencer.push(0, "a-again");
    sequencer.push(2, "c");
    assert.equal(sequencer.hasGap, true);
    sequencer.push(2, "c-again");
    sequencer.push(1, "b");
    sequencer.push(1, "b-again");
    sequencer.push(3, "d");
    sequencer.push(1.5, "bad");
    sequencer.push(undefined, "bad");
    assert.deepEqual(out, [[0, "a"], [1, "b"], [2, "c"], [3, "d"]]);
    assert.equal(sequencer.hasGap, false);
    assert.equal(sequencer.duplicates, 5);
});

// -- streamGenerate with a fake fetch -----------------------------------------------------

/** A Response whose body arrives in the given byte chunks; `fail` breaks the connection. */
function streamResponse(byteChunks, { fail = false, signal } = {}) {
    let index = 0;
    const body = new ReadableStream({
        pull(controller) {
            if (signal?.aborted) {
                controller.error(new DOMException("aborted", "AbortError"));
            } else if (index < byteChunks.length) {
                controller.enqueue(byteChunks[index++]);
            } else if (fail) {
                controller.error(new TypeError("network error"));
            } else {
                controller.close();
            }
        },
    });
    return new Response(body, { status: 200, headers: { "Content-Type": "text/event-stream" } });
}

/** Cut bytes into pieces of `size`, which splits multi-byte characters. */
function bytesIn(text, size) {
    const bytes = encoder.encode(text);
    const chunks = [];
    for (let i = 0; i < bytes.length; i += size) chunks.push(bytes.slice(i, i + size));
    return chunks;
}

async function run(response, { signal, fetchImpl } = {}) {
    const seen = { start: null, text: "", seqs: [], request: null };
    const outcome = await streamGenerate({
        fetch: fetchImpl ?? (async (url, init) => {
            seen.request = { url, init };
            return typeof response === "function" ? response(init) : response;
        }),
        body: { prompt: "p", existing_source: null, model_id: "m" },
        csrfToken: "token-1",
        signal,
        handlers: {
            onStart: (data) => (seen.start = data),
            onDelta: (text, seq) => {
                seen.text += text;
                seen.seqs.push(seq);
            },
        },
    });
    return { outcome, seen };
}

const EXPECTED_TEXT = 'root = Panel("Héllo → 世界 🎉", [a])\na = Text("line\\nbreak")\n';

test("streamGenerate: a complete stream, whatever the byte chunking", async () => {
    for (const size of [1, 2, 3, 7, 64, 100000]) {
        const { outcome, seen } = await run(streamResponse(bytesIn(STREAM, size)));
        assert.equal(outcome.status, "done", `size ${size}`);
        assert.equal(outcome.deltas, 2);
        assert.deepEqual(outcome.done, { request_id: "r1" });
        assert.equal(seen.text, EXPECTED_TEXT, `size ${size}`);
        assert.deepEqual(seen.seqs, [0, 1]);
        assert.equal(seen.start.model_id, "m");
    }
});

test("streamGenerate: POSTs JSON with the CSRF header and no key material", async () => {
    const { seen } = await run(streamResponse(bytesIn(STREAM, 64)));
    assert.equal(seen.request.url, "/api/generate");
    assert.equal(seen.request.init.method, "POST");
    assert.equal(seen.request.init.headers["X-FrameCraft-Token"], "token-1");
    assert.equal(seen.request.init.headers["Content-Type"], "application/json");
    assert.deepEqual(JSON.parse(seen.request.init.body), { prompt: "p", existing_source: null, model_id: "m" });
    assert.deepEqual(Object.keys(seen.request.init.headers).sort(), ["Accept", "Content-Type", "X-FrameCraft-Token"]);
});

test("streamGenerate: a repeated delta is applied once", async () => {
    const stream =
        frame("delta", { seq: 0, text: "a" }) + frame("delta", { seq: 0, text: "a" }) +
        frame("delta", { seq: 1, text: "b" }) + frame("done", { request_id: "r" });
    const { outcome, seen } = await run(streamResponse(bytesIn(stream, 5)));
    assert.equal(outcome.status, "done");
    assert.equal(seen.text, "ab");
});

test("streamGenerate: a stream that stops without done is a transport failure", async () => {
    const cut = STREAM.slice(0, STREAM.indexOf("event: done"));
    const { outcome, seen } = await run(streamResponse(bytesIn(cut, 16)));
    assert.equal(outcome.status, "transport");
    assert.equal(outcome.deltas, 2);
    assert.equal(seen.text, EXPECTED_TEXT, "the partial text was still delivered");
});

test("streamGenerate: a broken connection is a transport failure and keeps the partial text", async () => {
    const firstDelta = STREAM.slice(0, STREAM.indexOf("event: delta", STREAM.indexOf("event: delta") + 1));
    const { outcome, seen } = await run(streamResponse(bytesIn(firstDelta, 16), { fail: true }));
    assert.equal(outcome.status, "transport");
    assert.equal(seen.text, 'root = Panel("Héllo → 世界 🎉", [a])\n');
});

test("streamGenerate: a missing delta is a transport failure even when done arrives", async () => {
    const stream = frame("delta", { seq: 0, text: "a" }) + frame("delta", { seq: 2, text: "c" }) + frame("done", { request_id: "r" });
    const { outcome, seen } = await run(streamResponse(bytesIn(stream, 9)));
    assert.equal(outcome.status, "transport");
    assert.equal(seen.text, "a", "text after the gap is not applied out of order");
});

test("streamGenerate: an error event ends the stream; later events are ignored", async () => {
    const stream =
        frame("delta", { seq: 0, text: "a" }) + frame("error", { code: "provider_error", message: "The model failed." }) +
        frame("delta", { seq: 1, text: "b" }) + frame("done", { request_id: "r" });
    const { outcome, seen } = await run(streamResponse(bytesIn(stream, 1000)));
    assert.deepEqual(outcome, { status: "error", code: "provider_error", message: "The model failed.", deltas: 1 });
    assert.equal(seen.text, "a");
});

test("streamGenerate: an HTTP error returns the service's error envelope", async () => {
    const response = new Response(
        JSON.stringify({ error: { code: "generation_unavailable", message: "No model is configured.", details: null } }),
        { status: 503, headers: { "Content-Type": "application/json" } },
    );
    const { outcome } = await run(response);
    assert.deepEqual(outcome, { status: "http", code: "generation_unavailable", message: "No model is configured.", details: null, deltas: 0 });
    const plain = await run(new Response("nope", { status: 500 }));
    assert.equal(plain.outcome.status, "http");
    assert.equal(plain.outcome.code, "http_500");
});

test("streamGenerate: a refused connection is a transport failure", async () => {
    const { outcome } = await run(null, { fetchImpl: async () => { throw new TypeError("fetch failed"); } });
    assert.equal(outcome.status, "transport");
});

test("streamGenerate: cancel through AbortController", async () => {
    const controller = new AbortController();
    const bytes = bytesIn(STREAM.slice(0, STREAM.indexOf("event: done")), 12);
    let pulled = 0;
    const body = new ReadableStream({
        async pull(streamController) {
            if (pulled < bytes.length) {
                streamController.enqueue(bytes[pulled++]);
                if (pulled === 6) controller.abort();
            } else {
                await new Promise(() => undefined); // the model is still "thinking"
            }
        },
    });
    // This fake body never reacts to the signal on its own (a real fetch body would error):
    // streamGenerate has to end the read itself.
    const response = new Response(body, { status: 200 });
    const fetchImpl = async () => response;
    const result = await Promise.race([
        run(null, { signal: controller.signal, fetchImpl }),
        new Promise((resolve) => setTimeout(() => resolve("timeout"), 2000)),
    ]);
    assert.notEqual(result, "timeout", "cancel did not end the stream");
    assert.equal(result.outcome.status, "aborted");

    const before = new AbortController();
    before.abort();
    const refused = await run(null, {
        signal: before.signal,
        fetchImpl: async () => { throw new DOMException("aborted", "AbortError"); },
    });
    assert.equal(refused.outcome.status, "aborted");
});
