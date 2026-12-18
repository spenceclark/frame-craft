"""SSE framing: exact bytes, one line of data per event, order kept."""

from __future__ import annotations

import json
from collections.abc import AsyncIterator

import pytest

from framecraft.stream import (
    SSE_HEADERS,
    DeltaEvent,
    DoneEvent,
    ErrorEvent,
    StartEvent,
    StreamEvent,
    encode_event,
    encode_events,
    frame,
)


def test_start_event_bytes() -> None:
    event = StartEvent(request_id="r1", library_version="1.0.0", model_id="anthropic:m")
    assert encode_event(event) == (
        b'event: start\ndata: {"request_id":"r1","library_version":"1.0.0",'
        b'"model_id":"anthropic:m"}\n\n'
    )


def test_delta_event_bytes() -> None:
    assert encode_event(DeltaEvent(seq=0, text="root = ")) == (
        b'event: delta\ndata: {"seq":0,"text":"root = "}\n\n'
    )


def test_done_event_omits_missing_usage_and_timings() -> None:
    assert encode_event(DoneEvent(request_id="r1")) == (
        b'event: done\ndata: {"request_id":"r1"}\n\n'
    )
    full = DoneEvent("r1", usage={"input_tokens": 5, "output_tokens": 7}, timings={"total_ms": 9})
    assert encode_event(full) == (
        b'event: done\ndata: {"request_id":"r1","usage":{"input_tokens":5,"output_tokens":7},'
        b'"timings":{"total_ms":9}}\n\n'
    )


def test_error_event_bytes() -> None:
    assert encode_event(ErrorEvent(code="timeout", message="Too slow.")) == (
        b'event: error\ndata: {"code":"timeout","message":"Too slow."}\n\n'
    )


@pytest.mark.parametrize(
    "text",
    [
        "line one\nline two\r\n",
        'quote " and backslash \\',
        "Mat\u00e9riaux \u2014 \u77ff\u77f3",
        "",
    ],
)
def test_delta_text_round_trips_on_one_data_line(text: str) -> None:
    raw = encode_event(DeltaEvent(seq=3, text=text)).decode("utf-8")
    assert raw.endswith("\n\n")
    lines = raw[:-2].split("\n")
    assert len(lines) == 2  # the event line and exactly one data line
    assert lines[0] == "event: delta"
    assert lines[1].startswith("data: ")
    assert json.loads(lines[1][len("data: ") :]) == {"seq": 3, "text": text}


def test_non_ascii_text_is_sent_as_utf8_not_escapes() -> None:
    assert "Mat\u00e9riaux".encode() in encode_event(DeltaEvent(seq=0, text="Mat\u00e9riaux"))


@pytest.mark.parametrize("name", ["", "two\nlines", "a:b", "cr\r"])
def test_frame_rejects_unsafe_event_names(name: str) -> None:
    with pytest.raises(ValueError):
        frame(name, {})


def test_headers_forbid_caching_and_buffering() -> None:
    assert SSE_HEADERS["X-Accel-Buffering"] == "no"
    assert "no-cache" in SSE_HEADERS["Cache-Control"]
    assert "no-transform" in SSE_HEADERS["Cache-Control"]


async def test_encode_events_keeps_order_and_closes_the_source() -> None:
    closed: list[bool] = []

    async def source() -> AsyncIterator[StreamEvent]:
        try:
            yield StartEvent("r", "1.0.0", "m")
            yield DeltaEvent(0, "a")
            yield DeltaEvent(1, "b")
            yield DoneEvent("r")
        finally:
            closed.append(True)

    encoded = encode_events(source())
    first = await anext(encoded)
    second = await anext(encoded)
    assert first.startswith(b"event: start\n")
    assert second == b'event: delta\ndata: {"seq":0,"text":"a"}\n\n'
    assert closed == []
    await encoded.aclose()
    assert closed == [True]
