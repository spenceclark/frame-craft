"""The HTTP service: endpoint shapes, the SSE stream, security checks and error bodies."""

from __future__ import annotations

import asyncio
import importlib
import json
import sys
import types
from collections.abc import AsyncIterator
from pathlib import Path
from typing import cast

import httpx
import pytest
from fastapi import APIRouter, FastAPI
from generation_fakes import (
    MODEL_A,
    MODEL_B,
    FakeChatModel,
    Gate,
    make_service,
    text,
    wait_until,
)
from starlette.types import Message, Scope

from framecraft import config
from framecraft.api import CSRF_HEADER, MAX_BODY_BYTES, create_app
from framecraft.generation import ModelSettings

PORT = 8765
BASE = f"http://127.0.0.1:{PORT}"
PROGRAM = ['root = Panel("Gold", [gold])\n', 'gold = GoldBalance("Gold")']

type Json = dict[str, object]


def build(
    tmp_path: Path, model: FakeChatModel | None = None, *, include_deployment: bool = False
) -> FastAPI:
    service, _ = make_service(model or FakeChatModel([text(part) for part in PROGRAM]))
    return create_app(
        service=service,
        port=PORT,
        studio_dir=tmp_path / "studio",
        examples_dir=tmp_path / "examples",
        include_deployment=include_deployment,
    )


def client(app: FastAPI, base_url: str = BASE) -> httpx.AsyncClient:
    return httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url=base_url)


def token_of(app: FastAPI) -> dict[str, str]:
    return {CSRF_HEADER: cast(str, app.state.csrf_token)}


def error_code(response: httpx.Response) -> str:
    body = cast(Json, response.json())
    assert set(body) == {"error"}
    error = cast(Json, body["error"])
    assert set(error) == {"code", "message", "details"}
    assert isinstance(error["message"], str) and error["message"]
    return cast(str, error["code"])


def parse_sse(body: str) -> list[tuple[str, Json]]:
    events: list[tuple[str, Json]] = []
    for block in body.split("\n\n"):
        if not block:
            continue
        name_line, data_line = block.split("\n")
        assert name_line.startswith("event: ") and data_line.startswith("data: ")
        events.append((name_line[7:], cast(Json, json.loads(data_line[6:]))))
    return events


# -- endpoint shapes -------------------------------------------------------------------------


async def test_health_and_session(tmp_path: Path) -> None:
    app = build(tmp_path)
    async with client(app) as http:
        health = await http.get("/health")
        session = await http.get("/api/session")
    body = cast(Json, health.json())
    assert health.status_code == 200
    assert set(body) == {"status", "generation", "lua"}
    assert body["status"] == "ok" and body["generation"] is True
    assert isinstance(body["lua"], bool)
    assert session.json() == {"csrf_token": app.state.csrf_token}
    assert len(cast(str, app.state.csrf_token)) >= 32
    assert health.headers["cache-control"] == "no-store"
    assert health.headers["x-content-type-options"] == "nosniff"


def test_each_process_mints_its_own_token(tmp_path: Path) -> None:
    assert build(tmp_path).state.csrf_token != build(tmp_path).state.csrf_token


async def test_models_lists_only_usable_allowlisted_models(tmp_path: Path) -> None:
    async with client(build(tmp_path)) as http:
        response = await http.get("/api/models")
    assert response.json() == {
        "models": [
            {"id": MODEL_A, "label": "claude-test-a (anthropic)"},
            {"id": MODEL_B, "label": "gpt-test-b (openai)"},
        ],
        "default": MODEL_A,
    }


async def test_library_is_the_spec_plus_lua_files_in_load_order(tmp_path: Path) -> None:
    if not config.LIBRARY_SPEC_PATH.is_file():
        pytest.skip("library/library-spec.json is not there yet")
    async with client(build(tmp_path)) as http:
        response = await http.get("/api/library")
        body = cast(Json, response.json())
        lua_files = cast(list[str], body.pop("lua_files"))
        assert body == json.loads(config.LIBRARY_SPEC_PATH.read_text(encoding="utf-8"))
        assert body["id"] == "framecraft" and body["root"] == "Panel"
        assert all(url.startswith("/lua/") and url.endswith(".lua") for url in lua_files)
        assert len(set(lua_files)) == len(lua_files)
        groups = [url.split("/")[2] for url in lua_files]
        order = {"openui": 0, "generated": 1, "framecraft": 2}
        assert [order[group] for group in groups] == sorted(order[group] for group in groups)
        for url in lua_files:
            served = await http.get(url)
            assert served.status_code == 200, url
            assert served.headers["cache-control"] == "no-cache"


async def test_library_failure_is_a_uniform_503(tmp_path: Path) -> None:
    service, _ = make_service(FakeChatModel([text("x")]))
    app = create_app(
        service=service,
        port=PORT,
        studio_dir=tmp_path,
        examples_dir=tmp_path,
        library_path=tmp_path / "missing.json",
        include_deployment=False,
    )
    async with client(app) as http:
        response = await http.get("/api/library")
    assert response.status_code == 503 and error_code(response) == "library_unavailable"


async def test_examples_shape_order_and_titles(tmp_path: Path) -> None:
    examples = tmp_path / "examples"
    examples.mkdir()
    (examples / "b-list.oui").write_text('root = Panel("Raid \\"night\\"", [x])\n', "utf-8")
    (examples / "a_no_title.oui").write_text("x = Text(1)\n", "utf-8")
    (examples / "ignored.txt").write_text("not an example", "utf-8")
    (examples / "huge.oui").write_text("x" * (config.MAX_SOURCE_BYTES + 1), "utf-8")
    async with client(build(tmp_path)) as http:
        response = await http.get("/api/examples")
    assert response.json() == {
        "examples": [
            {"name": "a_no_title", "title": "A no title", "source": "x = Text(1)\n"},
            {
                "name": "b-list",
                "title": 'Raid "night"',
                "source": 'root = Panel("Raid \\"night\\"", [x])\n',
            },
        ]
    }


async def test_examples_tolerate_a_missing_directory(tmp_path: Path) -> None:
    async with client(build(tmp_path)) as http:
        response = await http.get("/api/examples")
    assert response.status_code == 200 and response.json() == {"examples": []}


async def test_checked_in_examples_are_served(tmp_path: Path) -> None:
    if not any(config.EXAMPLES_DIR.glob("*.oui")):
        pytest.skip("examples/*.oui are not there yet")
    service, _ = make_service(FakeChatModel([text("x")]))
    app = create_app(service=service, port=PORT, studio_dir=tmp_path, include_deployment=False)
    async with client(app) as http:
        examples = cast(list[dict[str, str]], (await http.get("/api/examples")).json()["examples"])
    assert [set(example) for example in examples] == [{"name", "title", "source"}] * len(examples)
    assert [example["name"] for example in examples] == sorted(e["name"] for e in examples)
    assert all(example["title"] and "root = " in example["source"] for example in examples)


# -- example mode: no key --------------------------------------------------------------------


async def test_without_a_key_generation_is_off_and_everything_else_works(tmp_path: Path) -> None:
    examples = tmp_path / "examples"
    examples.mkdir()
    (examples / "gold.oui").write_text('root = Panel("Gold", [])\n', "utf-8")
    settings = ModelSettings.from_env({"FRAMECRAFT_MODEL": "anthropic:claude-x"})
    app = create_app(
        settings=settings,
        port=PORT,
        studio_dir=tmp_path / "studio",
        examples_dir=examples,
        include_deployment=False,
    )
    async with client(app) as http:
        health = cast(Json, (await http.get("/health")).json())
        models = await http.get("/api/models")
        listed = await http.get("/api/examples")
        refused = await http.post("/api/generate", json={"prompt": "x"}, headers=token_of(app))
    assert health["status"] == "ok" and health["generation"] is False
    assert models.json() == {"models": [], "default": None}
    assert len(listed.json()["examples"]) == 1
    assert refused.status_code == 503
    assert refused.headers["content-type"].startswith("application/json")
    assert error_code(refused) == "generation_unavailable"
    assert "Examples still work" in refused.json()["error"]["message"]


# -- the stream over HTTP --------------------------------------------------------------------


async def test_generate_streams_the_exact_sse_sequence(tmp_path: Path) -> None:
    model = FakeChatModel([text(part) for part in PROGRAM])
    app = build(tmp_path, model)
    body = {"prompt": "A gold panel", "existing_source": None, "model_id": "configured-default"}
    async with client(app) as http:
        response = await http.post("/api/generate", json=body, headers=token_of(app))

    assert response.status_code == 200
    assert response.headers["content-type"] == "text/event-stream; charset=utf-8"
    assert response.headers["x-accel-buffering"] == "no"
    assert "no-cache" in response.headers["cache-control"]
    events = parse_sse(response.text)
    request_id = events[0][1]["request_id"]
    assert isinstance(request_id, str) and len(request_id) == 32
    timings = events[-1][1].pop("timings")
    assert isinstance(timings, dict) and "total_ms" in timings
    assert events == [
        ("start", {"request_id": request_id, "library_version": "9.9.9", "model_id": MODEL_A}),
        ("delta", {"seq": 0, "text": PROGRAM[0]}),
        ("delta", {"seq": 1, "text": PROGRAM[1]}),
        ("done", {"request_id": request_id}),
    ]
    assert model.finished == 1


async def test_generate_passes_the_edit_and_the_chosen_model(tmp_path: Path) -> None:
    model = FakeChatModel([text("root = Panel()")])
    app = build(tmp_path, model)
    body = {"prompt": "Add bags", "existing_source": "root = Old()", "model_id": MODEL_B}
    async with client(app) as http:
        response = await http.post("/api/generate", json=body, headers=token_of(app))
    assert parse_sse(response.text)[0][1]["model_id"] == MODEL_B
    user = model.calls[0][1].content
    assert isinstance(user, str) and "root = Old()" in user and "Add bags" in user


async def test_failures_after_the_stream_started_are_sse_error_events(tmp_path: Path) -> None:
    model = FakeChatModel([text("root = "), RuntimeError("secret detail")])
    app = build(tmp_path, model)
    async with client(app) as http:
        response = await http.post("/api/generate", json={"prompt": "x"}, headers=token_of(app))
    assert response.status_code == 200
    events = parse_sse(response.text)
    assert [name for name, _ in events] == ["start", "delta", "error"]
    assert events[-1][1] == {
        "code": "generation_failed",
        "message": "Generation failed unexpectedly.",
    }
    assert "secret detail" not in response.text


@pytest.mark.parametrize(
    ("body", "status", "code"),
    [
        ({"prompt": "x", "model_id": "anthropic:not-listed"}, 400, "model_not_allowed"),
        ({"prompt": "p" * 4001}, 413, "prompt_too_long"),
        ({"prompt": "x", "existing_source": "s" * 65537}, 413, "source_too_large"),
        ({"prompt": "  "}, 422, "invalid_prompt"),
        ({"prompt": 5}, 422, "invalid_request"),
        ({"existing_source": "x"}, 422, "invalid_request"),
    ],
)
async def test_requests_refused_before_streaming_are_json_errors(
    tmp_path: Path, body: Json, status: int, code: str
) -> None:
    model = FakeChatModel([text("root = Panel()")])
    app = build(tmp_path, model)
    async with client(app) as http:
        response = await http.post("/api/generate", json=body, headers=token_of(app))
    assert response.status_code == status
    assert response.headers["content-type"].startswith("application/json")
    assert error_code(response) == code
    assert model.started == 0


async def test_validation_errors_do_not_echo_the_request(tmp_path: Path) -> None:
    app = build(tmp_path)
    body = {"prompt": {"nested": "SECRETPROMPT"}}
    async with client(app) as http:
        response = await http.post("/api/generate", json=body, headers=token_of(app))
    assert response.status_code == 422 and "SECRETPROMPT" not in response.text
    details = response.json()["error"]["details"]
    assert details == [
        {"loc": ["body", "prompt"], "msg": "Input should be a valid string", "type": "string_type"}
    ]


async def test_client_disconnect_cancels_the_upstream_model_call(tmp_path: Path) -> None:
    """Drive the ASGI app directly: httpx's ASGITransport buffers and cannot disconnect."""
    model = FakeChatModel([text("root = "), Gate(), text("never sent")])
    app = build(tmp_path, model)
    payload = json.dumps({"prompt": "x"}).encode()
    scope: Scope = {
        "type": "http",
        "asgi": {"version": "3.0", "spec_version": "2.4"},
        "http_version": "1.1",
        "method": "POST",
        "scheme": "http",
        "path": "/api/generate",
        "raw_path": b"/api/generate",
        "query_string": b"",
        "root_path": "",
        "headers": [
            (b"host", f"127.0.0.1:{PORT}".encode()),
            (b"content-type", b"application/json"),
            (b"content-length", str(len(payload)).encode()),
            (CSRF_HEADER.lower().encode(), cast(str, app.state.csrf_token).encode()),
        ],
        "client": ("127.0.0.1", 50000),
        "server": ("127.0.0.1", PORT),
        "state": {},
    }
    sent: list[Message] = []
    body_sent = False
    disconnected = asyncio.Event()

    async def receive() -> Message:
        nonlocal body_sent
        if not body_sent:
            body_sent = True
            return {"type": "http.request", "body": payload, "more_body": False}
        await disconnected.wait()
        return {"type": "http.disconnect"}

    async def send(message: Message) -> None:
        sent.append(message)

    task = asyncio.create_task(app(scope, receive, send))
    await wait_until(lambda: any(b"event: delta" in m.get("body", b"") for m in sent), 2000)
    assert model.finished == 0  # the model call is still open, waiting for its next chunk
    disconnected.set()
    await asyncio.wait_for(task, timeout=5)

    assert model.cancelled == 1 and model.finished == 1
    bodies = b"".join(cast(bytes, m.get("body", b"")) for m in sent)
    assert b"never sent" not in bodies and b"event: done" not in bodies


# -- security --------------------------------------------------------------------------------


@pytest.mark.parametrize(
    "host",
    [
        "evil.example",
        f"evil.example:{PORT}",
        f"127.0.0.1.evil.example:{PORT}",
        "127.0.0.1:9999",
        "127.0.0.1",
        f"192.168.1.20:{PORT}",
        f"0.0.0.0:{PORT}",
        "",
    ],
)
async def test_non_loopback_or_wrong_port_host_is_rejected(tmp_path: Path, host: str) -> None:
    async with client(build(tmp_path)) as http:
        for path in ("/health", "/api/session", "/lua/openui/files.txt", "/"):
            response = await http.get(path, headers={"Host": host})
            assert response.status_code == 403, (path, host)
            assert error_code(response) == "host_not_allowed"


@pytest.mark.parametrize("host", [f"127.0.0.1:{PORT}", f"localhost:{PORT}", f"[::1]:{PORT}"])
async def test_loopback_names_with_the_port_are_accepted(tmp_path: Path, host: str) -> None:
    app = build(tmp_path)
    async with client(app, f"http://{host}") as http:
        assert (await http.get("/health")).status_code == 200
        same_origin = {**token_of(app), "Origin": f"http://{host}"}
        response = await http.post("/api/generate", json={"prompt": "x"}, headers=same_origin)
        assert response.status_code == 200
        assert "access-control-allow-origin" not in response.headers


@pytest.mark.parametrize(
    "origin",
    [
        "https://evil.example",
        "http://evil.example:8765",
        "null",
        "http://localhost:8765",  # another origin than the 127.0.0.1 this client talks to
        "https://127.0.0.1:8765",
        "http://127.0.0.1:3000",
    ],
)
async def test_cross_origin_requests_are_rejected(tmp_path: Path, origin: str) -> None:
    model = FakeChatModel([text("root = Panel()")])
    app = build(tmp_path, model)
    async with client(app) as http:
        read = await http.get("/api/session", headers={"Origin": origin})
        write = await http.post(
            "/api/generate", json={"prompt": "x"}, headers={**token_of(app), "Origin": origin}
        )
        preflight = await http.options(
            "/api/generate",
            headers={"Origin": origin, "Access-Control-Request-Method": "POST"},
        )
    for response in (read, write, preflight):
        assert response.status_code == 403
        assert error_code(response) == "origin_not_allowed"
        assert "access-control-allow-origin" not in response.headers
    assert "csrf_token" not in read.text
    assert model.started == 0


async def test_cross_site_fetch_metadata_is_rejected_for_the_api_and_for_writes(
    tmp_path: Path,
) -> None:
    (tmp_path / "studio").mkdir()
    (tmp_path / "studio" / "index.html").write_text("<h1>studio</h1>", "utf-8")
    app = build(tmp_path)
    async with client(app) as http:
        for site in ("cross-site", "same-site"):
            labelled = {"Sec-Fetch-Site": site}
            write = await http.post(
                "/api/generate", json={"prompt": "x"}, headers={**token_of(app), **labelled}
            )
            read = await http.get("/api/session", headers=labelled)
            assert write.status_code == 403 and error_code(write) == "origin_not_allowed"
            assert read.status_code == 403 and error_code(read) == "origin_not_allowed"
            # A link from another site may still open the Studio page itself.
            assert (await http.get("/", headers=labelled)).status_code == 200
        typed = await http.get("/api/session", headers={"Sec-Fetch-Site": "none"})
        assert typed.status_code == 200
        typed_write = await http.post(
            "/api/generate",
            json={"prompt": "x"},
            headers={**token_of(app), "Sec-Fetch-Site": "none"},
        )
        assert typed_write.status_code == 403
        same = await http.get("/api/session", headers={"Sec-Fetch-Site": "same-origin"})
        assert same.status_code == 200


@pytest.mark.parametrize("supplied", [None, "", "wrong", "caf\u00e9", "x" * 43])
async def test_generate_needs_the_session_token(tmp_path: Path, supplied: str | None) -> None:
    model = FakeChatModel([text("root = Panel()")])
    app = build(tmp_path, model)
    headers: list[tuple[bytes, bytes]] = []
    if supplied is not None:
        headers.append((CSRF_HEADER.encode(), supplied.encode("latin-1")))
    async with client(app) as http:
        response = await http.post("/api/generate", json={"prompt": "x"}, headers=headers)
    assert response.status_code == 403 and error_code(response) == "csrf_failed"
    assert model.started == 0


async def test_every_mutating_route_of_an_included_router_needs_the_token(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    router = APIRouter()
    hits: list[str] = []

    async def write(panel_id: str) -> dict[str, str]:
        hits.append(panel_id)
        return {"id": panel_id}

    async def read() -> dict[str, list[str]]:
        return {"panels": []}

    for method in ("POST", "PUT", "PATCH", "DELETE"):
        router.add_api_route("/api/panels/{panel_id}", write, methods=[method])
    router.add_api_route("/api/panels", read, methods=["GET"])
    stub = types.ModuleType("framecraft.deployment_api")
    stub.__dict__["router"] = router
    monkeypatch.setitem(sys.modules, "framecraft.deployment_api", stub)

    app = build(tmp_path, include_deployment=True)
    assert app.state.deployment_loaded is True
    async with client(app) as http:
        assert (await http.get("/api/panels")).json() == {"panels": []}
        for method in ("POST", "PUT", "PATCH", "DELETE"):
            refused = await http.request(method, "/api/panels/p1")
            assert refused.status_code == 403 and error_code(refused) == "csrf_failed"
        assert hits == []
        for method in ("POST", "PUT", "PATCH", "DELETE"):
            allowed = await http.request(method, "/api/panels/p1", headers=token_of(app))
            assert allowed.status_code == 200
    assert hits == ["p1"] * 4


async def test_app_starts_when_the_deployment_module_does_not_import(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    real_import = importlib.import_module

    def failing_import(name: str, package: str | None = None) -> types.ModuleType:
        if name == "framecraft.deployment_api":
            raise RuntimeError("half-written module")
        return real_import(name, package)

    monkeypatch.setattr(importlib, "import_module", failing_import)
    app = build(tmp_path, include_deployment=True)
    assert app.state.deployment_loaded is False
    async with client(app) as http:
        health = await http.get("/health")
        panels = await http.get("/api/panels")
    assert health.status_code == 200 and health.json()["status"] == "ok"
    assert panels.status_code == 404 and error_code(panels) == "not_found"


async def test_app_starts_with_whatever_deployment_module_is_checked_in(tmp_path: Path) -> None:
    app = build(tmp_path, include_deployment=True)
    async with client(app) as http:
        assert (await http.get("/health")).status_code == 200


# -- size caps -------------------------------------------------------------------------------


async def test_declared_oversize_body_is_rejected(tmp_path: Path) -> None:
    model = FakeChatModel([text("root = Panel()")])
    app = build(tmp_path, model)
    body = json.dumps({"prompt": "x", "existing_source": "s" * MAX_BODY_BYTES}).encode()
    headers = {**token_of(app), "Content-Type": "application/json"}
    async with client(app) as http:
        response = await http.post("/api/generate", content=body, headers=headers)
    assert response.status_code == 413 and error_code(response) == "payload_too_large"
    assert model.started == 0


async def test_chunked_oversize_body_is_rejected(tmp_path: Path) -> None:
    model = FakeChatModel([text("root = Panel()")])
    app = build(tmp_path, model)

    async def chunks() -> AsyncIterator[bytes]:
        yield b'{"prompt": "x", "existing_source": "'
        for _ in range(MAX_BODY_BYTES // 4096 + 2):
            yield b"s" * 4096
        yield b'"}'

    headers = {**token_of(app), "Content-Type": "application/json"}
    async with client(app) as http:
        response = await http.post("/api/generate", content=chunks(), headers=headers)
    assert response.status_code == 413 and error_code(response) == "payload_too_large"
    assert model.started == 0


# -- static files and unknown routes ---------------------------------------------------------


async def test_studio_is_served_at_the_root_and_dist_wins(tmp_path: Path) -> None:
    studio = tmp_path / "studio"
    studio.mkdir()
    (studio / "index.html").write_text("<h1>source</h1>", "utf-8")
    (studio / "app.js").write_text("export {};", "utf-8")
    async with client(build(tmp_path)) as http:
        index = await http.get("/")
        script = await http.get("/app.js")
    assert index.status_code == 200 and index.text == "<h1>source</h1>"
    assert index.headers["cache-control"] == "no-cache"
    assert script.headers["content-type"].startswith("text/javascript")

    (studio / "dist").mkdir()
    (studio / "dist" / "index.html").write_text("<h1>built</h1>", "utf-8")
    async with client(build(tmp_path)) as http:
        assert (await http.get("/")).text == "<h1>built</h1>"


async def test_missing_studio_and_unknown_paths_are_uniform_404s(tmp_path: Path) -> None:
    app = build(tmp_path)
    async with client(app) as http:
        for path in ("/", "/nope.html", "/api/nope", "/lua/nope.lua"):
            response = await http.get(path)
            assert response.status_code == 404, path
            assert error_code(response) == "not_found"
        unknown_write = await http.post("/api/nope", headers=token_of(app))
        assert unknown_write.status_code == 404 and error_code(unknown_write) == "not_found"


async def test_lua_tree_is_read_only_and_confined(tmp_path: Path) -> None:
    app = build(tmp_path)
    async with client(app) as http:
        listing = await http.get("/lua/openui/files.txt")
        write = await http.put("/lua/openui/files.txt", content=b"x", headers=token_of(app))
        escape = await http.get("/lua/%2e%2e/pyproject.toml")
        backslash = await http.get("/lua/..%5cpyproject.toml")
    assert listing.status_code == 200
    assert write.status_code == 405 and error_code(write) == "method_not_allowed"
    assert escape.status_code == 404 and backslash.status_code == 404
