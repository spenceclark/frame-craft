"""Server-sent events for ``POST /api/generate`` (docs/spec.md section 8, service contract).

Four events, each framed as ``event: <name>\\ndata: <json>\\n\\n``:

- ``start``  ``{"request_id", "library_version", "model_id"}``, always first.
- ``delta``  ``{"seq", "text"}``; ``seq`` counts from 0 and the client appends ``text`` once.
- ``done``   ``{"request_id", "usage"?, "timings"?}``, the only successful end.
- ``error``  ``{"code", "message"}``, the only failed end. The message is safe to show.

A stream ends with exactly one ``done`` or ``error``. A stream that just stops had its
transport cut, and the client must treat the partial text as incomplete.
"""

from __future__ import annotations

import contextlib
import json
from collections.abc import AsyncGenerator, AsyncIterable, AsyncIterator, Mapping
from dataclasses import dataclass
from typing import Final, Protocol, runtime_checkable

import anyio
from starlette.responses import StreamingResponse
from starlette.types import Receive, Scope, Send

__all__ = [
    "SSE_HEADERS",
    "SSE_MEDIA_TYPE",
    "DeltaEvent",
    "DoneEvent",
    "ErrorEvent",
    "EventStreamResponse",
    "StartEvent",
    "StreamEvent",
    "aclose_if_possible",
    "encode_event",
    "encode_events",
    "event_payload",
    "frame",
]

type JsonValue = None | bool | int | float | str | list[JsonValue] | dict[str, JsonValue]

SSE_MEDIA_TYPE: Final = "text/event-stream"
# No caching and no proxy or middleware buffering: every delta must reach the browser at once.
SSE_HEADERS: Final[Mapping[str, str]] = {
    "Cache-Control": "no-cache, no-store, no-transform",
    "X-Accel-Buffering": "no",
    "X-Content-Type-Options": "nosniff",
}
_CLOSE_GRACE_SECONDS: Final = 2.0


@dataclass(frozen=True, slots=True)
class StartEvent:
    """The request was accepted and the model call is about to begin."""

    request_id: str
    library_version: str
    model_id: str


@dataclass(frozen=True, slots=True)
class DeltaEvent:
    """One piece of assistant text. ``seq`` starts at 0 and rises by one per delta."""

    seq: int
    text: str


@dataclass(frozen=True, slots=True)
class DoneEvent:
    """The model finished normally. ``usage`` is present when the provider reported it."""

    request_id: str
    usage: Mapping[str, int] | None = None
    timings: Mapping[str, int] | None = None


@dataclass(frozen=True, slots=True)
class ErrorEvent:
    """The stream failed. ``message`` never contains provider or exception text."""

    code: str
    message: str


type StreamEvent = StartEvent | DeltaEvent | DoneEvent | ErrorEvent


def event_payload(event: StreamEvent) -> tuple[str, dict[str, JsonValue]]:
    """The SSE event name and JSON data object of one event."""
    match event:
        case StartEvent():
            return "start", {
                "request_id": event.request_id,
                "library_version": event.library_version,
                "model_id": event.model_id,
            }
        case DeltaEvent():
            return "delta", {"seq": event.seq, "text": event.text}
        case DoneEvent():
            data: dict[str, JsonValue] = {"request_id": event.request_id}
            if event.usage is not None:
                data["usage"] = dict(event.usage)
            if event.timings is not None:
                data["timings"] = dict(event.timings)
            return "done", data
        case ErrorEvent():
            return "error", {"code": event.code, "message": event.message}


def frame(name: str, data: Mapping[str, JsonValue]) -> bytes:
    """Frame one event. ``json.dumps`` escapes line breaks, so ``data`` is always one line."""
    if not name or any(ch in name for ch in "\r\n:"):
        raise ValueError(f"invalid SSE event name {name!r}")
    body = json.dumps(data, ensure_ascii=False, separators=(",", ":"), allow_nan=False)
    return f"event: {name}\ndata: {body}\n\n".encode()


def encode_event(event: StreamEvent) -> bytes:
    """One typed event as UTF-8 SSE bytes."""
    name, data = event_payload(event)
    return frame(name, data)


async def encode_events(events: AsyncIterator[StreamEvent]) -> AsyncGenerator[bytes]:
    """Encode events one by one as they arrive. Closing this closes ``events`` too."""
    try:
        async for event in events:
            yield encode_event(event)
    finally:
        await aclose_if_possible(events)


@runtime_checkable
class _Closable(Protocol):
    async def aclose(self) -> None: ...


async def aclose_if_possible(iterator: object) -> None:
    """Close an async generator (or anything else with ``aclose``); a no-op otherwise."""
    if isinstance(iterator, _Closable):
        await iterator.aclose()


class EventStreamResponse(StreamingResponse):
    """A streaming response that notices a client disconnect while it is waiting.

    Starlette's ``StreamingResponse`` only learns about a disconnect from a failed send on
    newer ASGI servers, so a client that leaves while the model is still thinking would keep
    the provider call running. This response always watches ``receive`` for
    ``http.disconnect``, cancels the body iterator at once and closes it, which cancels the
    upstream model call.
    """

    media_type = SSE_MEDIA_TYPE

    def __init__(self, content: AsyncIterable[bytes], status_code: int = 200) -> None:
        super().__init__(content, status_code=status_code, headers=dict(SSE_HEADERS))

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        try:
            async with anyio.create_task_group() as group:

                async def watch_disconnect() -> None:
                    await self.listen_for_disconnect(receive)
                    group.cancel_scope.cancel()

                group.start_soon(watch_disconnect)
                with contextlib.suppress(OSError):  # the client went away mid-send
                    await self.stream_response(send)
                group.cancel_scope.cancel()
        finally:
            with anyio.move_on_after(_CLOSE_GRACE_SECONDS, shield=True):
                await aclose_if_possible(self.body_iterator)
