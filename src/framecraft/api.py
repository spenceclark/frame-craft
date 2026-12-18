"""The local FrameCraft Studio service (docs/contracts.md section 7).

``create_app()`` builds the FastAPI app: health, session token, library, models, examples
and the streaming ``POST /api/generate``; the deployment router when it imports; the shared
Lua tree at ``/lua/`` and Studio at ``/``.

Run it::

    uv run python -m framecraft.api                  # 127.0.0.1:8765
    uv run uvicorn framecraft.api:create_app --factory --host 127.0.0.1 --port 8765

Security, for every route including mounts and the deployment router:

- The Host header must be a loopback name with the service port (stops DNS rebinding).
- A request with an Origin header must be same-origin, and browser requests labelled
  cross-site are refused for ``/api/`` and for every write. There is no CORS middleware.
- POST, PUT, PATCH and DELETE need ``X-FrameCraft-Token`` equal to the token from
  ``GET /api/session``. The token is minted per process.
- Request bodies are capped.

Errors are always ``{"error": {"code", "message", "details"}}``. A generation request that
is refused before it starts gets such an error with a 4xx or 503 status; once the stream
has started, failures arrive as SSE ``error`` events.
"""

from __future__ import annotations

import argparse
import hmac
import importlib
import json
import logging
import mimetypes
import os
import re
import secrets
import time
from collections.abc import Mapping, Sequence
from pathlib import Path
from typing import Final, cast

import uvicorn
from fastapi import APIRouter, FastAPI, HTTPException, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, ConfigDict
from starlette.datastructures import Headers, MutableHeaders
from starlette.exceptions import HTTPException as StarletteHTTPException
from starlette.types import ASGIApp, Message, Receive, Scope, Send

from framecraft import config, gamedata, luart, registry
from framecraft.agent import DesignAssistant
from framecraft.generation import (
    GenerationRejected,
    GenerationRequest,
    GenerationService,
    ModelSettings,
    load_environment,
)
from framecraft.stream import EventStreamResponse, encode_events
from framecraft.validate import validate_source

__all__ = [
    "CSRF_HEADER",
    "ENV_PORT",
    "MAX_BODY_BYTES",
    "GenerateBody",
    "SecurityMiddleware",
    "create_app",
    "error_body",
    "main",
]

logger = logging.getLogger("framecraft.api")

CSRF_HEADER: Final = "X-FrameCraft-Token"
ENV_PORT: Final = "FRAMECRAFT_PORT"
# The largest legitimate body is a 64 KiB definition, JSON-escaped, plus a prompt.
MAX_BODY_BYTES: Final = 4 * config.MAX_SOURCE_BYTES
LUA_URL_PREFIX: Final = "/lua"
_LOOPBACK_NAMES: Final = ("127.0.0.1", "localhost", "[::1]")
_SAFE_METHODS: Final = frozenset({"GET", "HEAD", "OPTIONS"})
_API_METHODS: Final = ("GET", "POST", "PUT", "PATCH", "DELETE")
_LUA_GROUPS: Final = ("openui", "library", "framecraft")
_MAX_EXAMPLES: Final = 50
_LUA_PROBE_SOURCE: Final = 'root = Panel("Health", [])'
_ROOT_TITLE: Final = re.compile(r'^\s*root\s*=\s*[A-Z]\w*\(\s*("(?:[^"\\\n]|\\.)*")', re.MULTILINE)
_STATUS_CODES: Final[Mapping[int, str]] = {
    400: "bad_request",
    401: "unauthorized",
    403: "forbidden",
    404: "not_found",
    405: "method_not_allowed",
    409: "conflict",
    413: "payload_too_large",
    415: "unsupported_media_type",
    422: "invalid_request",
    429: "rate_limited",
    500: "internal_error",
    503: "unavailable",
}
_STATIC_TYPES: Final[Mapping[str, str]] = {
    ".js": "text/javascript",
    ".mjs": "text/javascript",
    ".css": "text/css",
    ".wasm": "application/wasm",
    ".lua": "text/plain",
    ".oui": "text/plain",
}


# -- errors ----------------------------------------------------------------------------------


def error_body(code: str, message: str, details: object = None) -> dict[str, object]:
    """The one error shape every endpoint uses."""
    return {"error": {"code": code, "message": message, "details": details}}


def _error_response(status: int, code: str, message: str, details: object = None) -> JSONResponse:
    return JSONResponse(error_body(code, message, details), status_code=status)


def _api_error(status: int, code: str, message: str, details: object = None) -> HTTPException:
    return HTTPException(status, detail={"code": code, "message": message, "details": details})


async def _http_error_handler(_: Request, exc: Exception) -> JSONResponse:
    assert isinstance(exc, StarletteHTTPException)
    status = exc.status_code
    code = _STATUS_CODES.get(status, "error")
    # Starlette types detail as str, but FastAPI routes also raise mappings and lists.
    detail = cast(object, exc.detail)
    body: dict[str, object]
    if isinstance(detail, Mapping):
        data = cast(Mapping[str, object], detail)
        nested = data.get("error")
        if isinstance(nested, Mapping):
            data = cast(Mapping[str, object], nested)
        if isinstance(data.get("code"), str) and isinstance(data.get("message"), str):
            body = error_body(str(data["code"]), str(data["message"]), data.get("details"))
        else:
            body = error_body(code, "The request failed.", dict(data))
    elif isinstance(detail, str):
        body = error_body(code, detail)
    else:
        body = error_body(code, "The request failed.", detail)
    return JSONResponse(body, status_code=status, headers=exc.headers)


async def _validation_error_handler(_: Request, exc: Exception) -> JSONResponse:
    assert isinstance(exc, RequestValidationError)
    details: list[dict[str, object]] = []
    for raw in exc.errors()[:20]:
        item = cast(Mapping[str, object], raw)
        # ``input`` and ``ctx`` are left out: they echo the request body.
        location = [str(part) for part in cast(Sequence[object], item.get("loc", ()))]
        details.append({"loc": location, "msg": str(item.get("msg", "")), "type": item.get("type")})
    return _error_response(422, "invalid_request", "The request body is not valid.", details)


async def _server_error_handler(_: Request, exc: Exception) -> JSONResponse:
    logger.error("unhandled error (%s)", type(exc).__name__)
    return _error_response(500, "internal_error", "The service hit an unexpected error.")


# -- security --------------------------------------------------------------------------------


class SecurityMiddleware:
    """Host, Origin, CSRF and size checks for every HTTP request, as plain ASGI.

    A request that may change something has its body read here, up to the cap, and replayed
    to the app. After the replay the app talks to the server's own ``receive`` again, so
    streaming responses still see the client disconnect.
    """

    def __init__(self, app: ASGIApp, *, token: str, port: int, max_body_bytes: int) -> None:
        self.app = app
        self._token = token.encode()
        self._port = port
        self._max_body_bytes = max_body_bytes

    def _allowed_hosts(self, scope: Scope) -> frozenset[str]:
        ports = {self._port}
        server: object = scope.get("server")
        if isinstance(server, tuple | list):
            bound = cast(Sequence[object], server)
            if len(bound) == 2 and isinstance(bound[1], int):
                ports.add(bound[1])
        hosts = {f"{name}:{port}" for name in _LOOPBACK_NAMES for port in ports}
        if 80 in ports:
            hosts.update(_LOOPBACK_NAMES)
        return frozenset(hosts)

    def _check(self, scope: Scope, headers: Headers) -> JSONResponse | None:
        host = headers.get("host", "").strip().lower()
        if host not in self._allowed_hosts(scope):
            return _error_response(
                403,
                "host_not_allowed",
                "This service only answers requests sent to its own loopback address and port.",
            )
        origin = headers.get("origin")
        if origin is not None and origin.strip().lower() != f"http://{host}":
            return _error_response(
                403, "origin_not_allowed", "Cross-origin requests are not allowed."
            )
        method = str(scope.get("method", "GET")).upper()
        safe = method in _SAFE_METHODS
        # Browsers label every request. Non-browser clients send no label and still need
        # the token to write. "none" is a person typing the address, which only reads.
        site = headers.get("sec-fetch-site", "same-origin").strip().lower()
        is_api = str(scope.get("path", "")).startswith("/api/")
        allowed_sites = ("same-origin", "none") if safe else ("same-origin",)
        if (not safe or is_api) and site not in allowed_sites:
            return _error_response(
                403, "origin_not_allowed", "Cross-origin requests are not allowed."
            )
        if safe:
            return None
        supplied = headers.get(CSRF_HEADER, "").encode()
        if not hmac.compare_digest(supplied, self._token):
            return _error_response(
                403,
                "csrf_failed",
                f"Missing or wrong {CSRF_HEADER} header. Get the token from GET /api/session.",
            )
        length = headers.get("content-length", "0").strip()
        if not length.isdecimal() or int(length) > self._max_body_bytes:
            return self._too_large()
        return None

    def _too_large(self) -> JSONResponse:
        return _error_response(
            413,
            "payload_too_large",
            f"The request body is larger than {self._max_body_bytes} bytes.",
        )

    async def _read_body(self, receive: Receive) -> bytes | JSONResponse | None:
        """The whole request body, a 413 when it passes the cap, or None when the client left."""
        chunks: list[bytes] = []
        size = 0
        while True:
            message = await receive()
            if message["type"] == "http.disconnect":
                return None
            if message["type"] != "http.request":
                continue
            chunk = cast(bytes, message.get("body", b""))
            size += len(chunk)
            if size > self._max_body_bytes:
                return self._too_large()
            chunks.append(chunk)
            if not message.get("more_body", False):
                return b"".join(chunks)

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] == "websocket":
            await send({"type": "websocket.close", "code": 1008})
            return
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return
        rejection = self._check(scope, Headers(scope=scope))
        if rejection is not None:
            await rejection(scope, receive, send)
            return
        app_receive = receive
        if str(scope.get("method", "GET")).upper() not in _SAFE_METHODS:
            body = await self._read_body(receive)
            if body is None:
                return
            if isinstance(body, JSONResponse):
                await body(scope, receive, send)
                return
            replayed = False

            async def replay_body() -> Message:
                nonlocal replayed
                if replayed:
                    return await receive()
                replayed = True
                return {"type": "http.request", "body": body, "more_body": False}

            app_receive = replay_body
        path = str(scope.get("path", ""))
        cache = "no-store" if path.startswith("/api/") or path == "/health" else "no-cache"

        async def send_with_headers(message: Message) -> None:
            if message["type"] == "http.response.start":
                headers = MutableHeaders(scope=message)
                headers.setdefault("Cache-Control", cache)
                headers.setdefault("X-Content-Type-Options", "nosniff")
                headers.setdefault("Referrer-Policy", "no-referrer")
                headers.setdefault("Cross-Origin-Resource-Policy", "same-origin")
            await send(message)

        await self.app(scope, app_receive, send_with_headers)


# -- request and response data ---------------------------------------------------------------


class GenerateBody(BaseModel):
    """``POST /api/generate``. ``assistant`` opts in to the design-assistant step."""

    model_config = ConfigDict(extra="ignore", protected_namespaces=())

    prompt: str
    existing_source: str | None = None
    model_id: str | None = None
    assistant: bool = False


class _LuaProbe:
    """Whether the trusted Lua validator works, checked at most every few seconds.

    It runs a one-line program through ``framecraft.validate``: the same runtime, library
    and code path that deployment relies on.
    """

    def __init__(self, ttl_seconds: float = 5.0) -> None:
        self._ttl = ttl_seconds
        self._checked_at: float | None = None
        self._ready = False

    def ready(self) -> bool:
        now = time.monotonic()
        if self._checked_at is None or now - self._checked_at > self._ttl:
            try:
                validate_source(_LUA_PROBE_SOURCE)
                self._ready = True
            except Exception:  # missing lupa, missing files or a broken runtime: not ready
                self._ready = False
            self._checked_at = now
        return self._ready


def _lua_urls() -> list[str]:
    urls: list[str] = []
    for group in _LUA_GROUPS:
        for path in luart.group_files(group):
            try:
                relative = path.resolve().relative_to(config.LUA_DIR.resolve())
            except ValueError:
                continue
            if path.is_file():
                urls.append(f"{LUA_URL_PREFIX}/{relative.as_posix()}")
    return urls


def _example_title(source: str, fallback: str) -> str:
    match = _ROOT_TITLE.search(source)
    if match is not None:
        try:
            title: object = json.loads(match.group(1))
        except ValueError:
            title = None
        if isinstance(title, str) and title.strip():
            return title.strip()[: config.MAX_TITLE_CHARS]
    return fallback.replace("-", " ").replace("_", " ").strip().capitalize() or fallback


def _load_examples(directory: Path) -> list[dict[str, str]]:
    """``examples/*.oui`` by name. A missing or empty directory gives an empty list."""
    examples: list[dict[str, str]] = []
    try:
        paths = sorted(directory.glob("*.oui"), key=lambda path: path.name)
    except OSError:
        return examples
    for path in paths[:_MAX_EXAMPLES]:
        try:
            if not path.is_file() or path.stat().st_size > config.MAX_SOURCE_BYTES:
                continue
            source = path.read_text(encoding="utf-8")
        except OSError, UnicodeDecodeError:
            continue
        examples.append(
            {"name": path.stem, "title": _example_title(source, path.stem), "source": source}
        )
    return examples


def _deployment_router() -> APIRouter | None:
    """The deployment workstream's router, or None while that module does not import."""
    try:
        module = importlib.import_module("framecraft.deployment_api")
    except Exception as exc:  # a half-written module can raise anything; the app still starts
        logger.warning(
            "deployment API not loaded (%s); panel and deployment routes are off",
            type(exc).__name__,
        )
        return None
    router: object = getattr(module, "router", None)
    if not isinstance(router, APIRouter):
        logger.warning("framecraft.deployment_api has no APIRouter named 'router'")
        return None
    return router


def _design_assistant() -> DesignAssistant | None:
    """The opt-in design assistant, or None when the library cannot be loaded."""
    try:
        return DesignAssistant.from_registry()
    except (OSError, ValueError) as exc:
        logger.warning("design assistant not available (%s)", type(exc).__name__)
        return None


def _studio_directory(studio_dir: Path) -> Path | None:
    for candidate in (studio_dir / "dist", studio_dir):
        if candidate.is_dir():
            return candidate
    return None


def _ensure_logging() -> None:
    """Make the per-request log lines visible when nothing else configured logging."""
    package_logger = logging.getLogger("framecraft")
    if package_logger.handlers or logging.getLogger().handlers:
        return
    handler = logging.StreamHandler()
    handler.setFormatter(logging.Formatter("%(asctime)s %(levelname)s %(name)s %(message)s"))
    package_logger.addHandler(handler)
    package_logger.setLevel(logging.INFO)


def _configured_port() -> int:
    raw = os.environ.get(ENV_PORT, "").strip()
    return int(raw) if raw.isdecimal() and 0 < int(raw) < 65536 else config.DEFAULT_PORT


# -- the app ---------------------------------------------------------------------------------


def create_app(
    *,
    service: GenerationService | None = None,
    settings: ModelSettings | None = None,
    port: int | None = None,
    studio_dir: Path | None = None,
    examples_dir: Path | None = None,
    library_path: Path | None = None,
    include_deployment: bool = True,
) -> FastAPI:
    """Build the Studio service.

    With no arguments it loads ``.env`` and the real library. Tests pass a ``service`` (with
    a fake model factory) or ``settings`` so nothing reads the developer's environment.
    """
    if service is None:
        if settings is None:
            _ensure_logging()
            settings = load_environment()
        service = GenerationService(
            settings, brief_builder=_design_assistant(), game_data=gamedata.load_default()
        )
    generation = service
    token = secrets.token_urlsafe(32)
    lua_probe = _LuaProbe()
    examples_path = examples_dir if examples_dir is not None else config.EXAMPLES_DIR
    for suffix, media_type in _STATIC_TYPES.items():
        mimetypes.add_type(media_type, suffix)  # the Windows registry can map these wrongly

    app = FastAPI(
        title="FrameCraft Studio",
        version=config.ADDON_VERSION,
        docs_url=None,
        redoc_url=None,
        openapi_url=None,
        telemetry={
            "tracing": False,
            "metrics": False,
            "logs": False,
            "operation_spans": False,
            "auto_configure": False,
        },
    )
    app.state.csrf_token = token
    app.state.generation = generation
    app.add_middleware(
        SecurityMiddleware,
        token=token,
        port=port if port is not None else _configured_port(),
        max_body_bytes=MAX_BODY_BYTES,
    )
    app.add_exception_handler(StarletteHTTPException, _http_error_handler)
    app.add_exception_handler(RequestValidationError, _validation_error_handler)
    app.add_exception_handler(Exception, _server_error_handler)

    def health() -> dict[str, object]:
        return {"status": "ok", "generation": generation.available, "lua": lua_probe.ready()}

    def session() -> dict[str, str]:
        return {"csrf_token": token}

    def library() -> dict[str, object]:
        try:
            spec: dict[str, object] = dict(registry.load_spec(library_path))
        except (OSError, ValueError) as exc:
            logger.warning("library spec not loaded (%s)", type(exc).__name__)
            raise _api_error(
                503, "library_unavailable", "The component library could not be loaded."
            ) from None
        spec["lua_files"] = _lua_urls()
        return spec

    def models() -> dict[str, object]:
        options = [{"id": option.id, "label": option.label} for option in generation.models()]
        return {"models": options, "default": generation.default_model()}

    def examples() -> dict[str, object]:
        return {"examples": _load_examples(examples_path)}

    async def generate(body: GenerateBody) -> EventStreamResponse:
        request = GenerationRequest(
            prompt=body.prompt,
            existing_source=body.existing_source,
            model_id=body.model_id,
            use_assistant=body.assistant,
        )
        try:
            prepared = generation.prepare(request)
        except GenerationRejected as rejected:
            raise _api_error(rejected.status, rejected.code, rejected.message) from None
        return EventStreamResponse(encode_events(generation.stream(prepared)))

    app.add_api_route("/health", health, methods=["GET"])
    app.add_api_route("/api/session", session, methods=["GET"])
    app.add_api_route("/api/library", library, methods=["GET"])
    app.add_api_route("/api/models", models, methods=["GET"])
    app.add_api_route("/api/examples", examples, methods=["GET"])
    app.add_api_route("/api/generate", generate, methods=["POST"], response_model=None)

    router = _deployment_router() if include_deployment else None
    if router is not None:
        app.include_router(router)
    app.state.deployment_loaded = router is not None

    def unknown_api(rest: str) -> None:
        raise _api_error(404, "not_found", "No such API endpoint.")

    app.add_api_route("/api/{rest:path}", unknown_api, methods=list(_API_METHODS))

    if config.LUA_DIR.is_dir():
        app.mount(LUA_URL_PREFIX, StaticFiles(directory=config.LUA_DIR), name="lua")
    studio = _studio_directory(studio_dir if studio_dir is not None else config.STUDIO_DIR)
    if studio is not None:
        app.mount("/", StaticFiles(directory=studio, html=True), name="studio")
    return app


def main(argv: Sequence[str] | None = None) -> int:
    """Serve Studio on a loopback address."""
    parser = argparse.ArgumentParser(prog="python -m framecraft.api", description=main.__doc__)
    parser.add_argument("--host", choices=("127.0.0.1", "localhost", "::1"), default="127.0.0.1")
    parser.add_argument("--port", type=int, default=_configured_port())
    args = parser.parse_args(argv)
    host, port = cast(str, args.host), cast(int, args.port)
    _ensure_logging()
    uvicorn.run(create_app(port=port), host=host, port=port, log_level="info")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
