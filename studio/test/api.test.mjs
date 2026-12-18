// The service client: CSRF header on mutating requests, one retry after the service restarted,
// and the error envelope (docs/contracts.md section 7) turned into lines for the user.
import assert from "node:assert/strict";
import { test } from "node:test";

import { ApiError, createApi, describeDetails } from "../src/api.js";

/** A fake fetch that answers from a list of [status, body] pairs and records the requests. */
function fakeFetch(answers) {
    const requests = [];
    const fetchImpl = async (path, init) => {
        requests.push({ path, method: init.method, headers: init.headers, body: init.body });
        const [status, body] = answers.shift() ?? [500, { error: { code: "no_answer", message: "test ran out of answers" } }];
        return new Response(status === 204 ? null : JSON.stringify(body), { status });
    };
    return { fetchImpl, requests };
}

test("a mutating request fetches the token first and sends it in X-FrameCraft-Token", async () => {
    const { fetchImpl, requests } = fakeFetch([
        [200, { csrf_token: "tok-1" }],
        [201, { id: "p1", title: "A", source: "root = Panel(\"A\", [])", enabled: false }],
        [200, { panels: [] }],
    ]);
    const api = createApi(fetchImpl);
    await api.panels.create({ title: "A", source: "root = Panel(\"A\", [])", enabled: false });
    await api.panels.list();
    assert.deepEqual(requests.map((r) => `${r.method} ${r.path}`), ["GET /api/session", "POST /api/panels", "GET /api/panels"]);
    assert.equal(requests[1].headers["X-FrameCraft-Token"], "tok-1");
    assert.equal(requests[0].headers["X-FrameCraft-Token"], undefined, "GET requests carry no token");
    assert.equal(requests[2].headers["X-FrameCraft-Token"], undefined);
});

test("csrf_failed is retried once with a fresh token, then reported", async () => {
    const csrf = { error: { code: "csrf_failed", message: "Missing or wrong token." } };
    const first = fakeFetch([
        [200, { csrf_token: "old" }],
        [403, csrf],
        [200, { csrf_token: "new" }],
        [204, null],
    ]);
    const api = createApi(first.fetchImpl);
    assert.equal(await api.panels.remove("p 1"), null);
    assert.deepEqual(first.requests.map((r) => `${r.method} ${r.path}`), [
        "GET /api/session", "DELETE /api/panels/p%201", "GET /api/session", "DELETE /api/panels/p%201",
    ]);
    assert.equal(first.requests[3].headers["X-FrameCraft-Token"], "new");

    const second = fakeFetch([[200, { csrf_token: "a" }], [403, csrf], [200, { csrf_token: "b" }], [403, csrf]]);
    await assert.rejects(createApi(second.fetchImpl).panels.remove("p1"), (error) => {
        assert.ok(error instanceof ApiError);
        assert.equal(error.code, "csrf_failed");
        return true;
    });
    assert.equal(second.requests.length, 4, "exactly one retry");
});

test("a 422 carries the service's code, message and details", async () => {
    const details = { errors: [{ code: "unknown-component", message: "no component \"Foo\"", statementId: "a", line: 2 }], unresolved: ["b"], orphans: [], incomplete: false };
    const { fetchImpl } = fakeFetch([[200, { csrf_token: "t" }], [422, { error: { code: "invalid_source", message: "The program is not valid.", details } }]]);
    await assert.rejects(createApi(fetchImpl).panels.create({ title: "A", source: "x", enabled: false }), (error) => {
        assert.ok(error instanceof ApiError);
        assert.equal(error.status, 422);
        assert.equal(error.code, "invalid_source");
        assert.equal(error.message, "The program is not valid.");
        assert.deepEqual(describeDetails(error.details), [
            "unknown-component: no component \"Foo\" (a, line 2)",
            "unresolved names: b",
        ]);
        return true;
    });
});

test("a network failure is an ApiError, not a raw TypeError", async () => {
    const api = createApi(async () => { throw new TypeError("fetch failed"); });
    await assert.rejects(api.health(), (error) => error instanceof ApiError && error.code === "unreachable");
});

test("describeDetails: failed panels of a refused deployment are named", () => {
    const lines = describeDetails({
        panels: [
            { id: "p1", title: "Raid night", errors: [{ code: "missing-required", message: "missing required field \"/maximum\"" }], unresolved: [], incomplete: false },
            { id: "p2", errors: [], unresolved: ["ghost"], incomplete: true },
        ],
    });
    assert.deepEqual(lines, [
        "\"Raid night\": missing-required: missing required field \"/maximum\"",
        "\"p2\": unresolved names: ghost",
        "\"p2\": the program is incomplete",
    ]);
});

test("describeDetails: request field errors, target details and unknown shapes", () => {
    assert.deepEqual(
        describeDetails([{ loc: ["body", "title"], type: "string_too_long", msg: "String should have at most 80 characters" }, { message: "plain" }]),
        ["body.title: String should have at most 80 characters", "plain"],
    );
    assert.deepEqual(describeDetails({ path: "C:\\Temp\\X", reason: "not-an-addon" }), ["path: C:\\Temp\\X", "reason: not-an-addon"]);
    assert.deepEqual(describeDetails(undefined), []);
    assert.deepEqual(describeDetails("text"), []);
});
