"""The generation path with fake models: event sequence, text extraction, cancellation,
errors before and after output, allowlist, caps and configuration."""

from __future__ import annotations

import asyncio
import logging
from collections.abc import Callable

import langsmith.utils
import pytest
from generation_fakes import (
    LIBRARY,
    MODEL_A,
    MODEL_B,
    SETTINGS,
    FakeChatModel,
    Gate,
    ScriptedLangChainModel,
    blocks,
    collect,
    make_service,
    text,
    wait_until,
)
from langchain_core.messages import AIMessageChunk, HumanMessage, SystemMessage
from langchain_core.messages.tool import tool_call_chunk

from framecraft import config
from framecraft.generation import (
    DEFAULT_MODEL_ALIAS,
    GenerationLimits,
    GenerationRejected,
    GenerationRequest,
    GenerationService,
    ModelSettings,
    classify_exception,
    default_model_factory,
    extract_text,
    with_default_model,
)
from framecraft.stream import DeltaEvent, DoneEvent, ErrorEvent, StartEvent, StreamEvent

REQUEST = GenerationRequest(prompt="A gold panel")
PROGRAM = ['root = Panel("Gold", [gold])', "\n", 'gold = GoldBalance("Gold")']


class ProviderError(Exception):
    """Looks like a provider SDK error: a status code and a message that must not leak."""

    def __init__(self, status_code: int) -> None:
        super().__init__("upstream said: key sk-live-SECRET is wrong")
        self.status_code = status_code


def ticking_clock(step: float = 0.25) -> Callable[[], float]:
    now = 100.0

    def clock() -> float:
        nonlocal now
        now += step
        return now

    return clock


def kinds(events: list[StreamEvent]) -> list[str]:
    return [type(event).__name__ for event in events]


# -- the happy path --------------------------------------------------------------------------


async def test_exact_event_sequence_for_deterministic_chunks() -> None:
    model = FakeChatModel([text(part) for part in PROGRAM])
    service, factory = make_service(model, clock=ticking_clock())

    events = await collect(service.generate(REQUEST))

    start = events[0]
    assert isinstance(start, StartEvent)
    assert len(start.request_id) == 32
    assert events == [
        StartEvent(request_id=start.request_id, library_version="9.9.9", model_id=MODEL_A),
        DeltaEvent(seq=0, text=PROGRAM[0]),
        DeltaEvent(seq=1, text=PROGRAM[1]),
        DeltaEvent(seq=2, text=PROGRAM[2]),
        DoneEvent(
            request_id=start.request_id,
            usage=None,
            timings={"total_ms": 1500, "first_delta_ms": 500},
        ),
    ]
    assert factory.requests == [(MODEL_A, 4096, 60.0)]
    assert model.started == 1 and model.exhausted == 1 and model.finished == 1


async def test_messages_are_a_system_prompt_and_one_user_turn() -> None:
    model = FakeChatModel([text("root = Panel()")])
    service, _ = make_service(model)

    await collect(service.generate(GenerationRequest("Add a bar", 'root = Panel("Old", [])')))

    (messages,) = model.calls
    assert [type(message) for message in messages] == [SystemMessage, HumanMessage]
    assert messages[0].content == service.system_prompt
    user = messages[1].content
    assert isinstance(user, str)
    assert "<request>\nAdd a bar\n</request>" in user
    assert '<current_definition>\nroot = Panel("Old", [])\n</current_definition>' in user
    assert "complete replacement program" in user
    run_config = model.configs[0]
    assert run_config is not None
    assert "Add a bar" not in str(run_config)


async def test_usage_is_merged_and_reported_when_the_provider_sends_it() -> None:
    first = AIMessageChunk(
        content="root = ",
        usage_metadata={"input_tokens": 900, "output_tokens": 1, "total_tokens": 901},
    )
    last = AIMessageChunk(
        content="Panel()",
        usage_metadata={"input_tokens": 0, "output_tokens": 41, "total_tokens": 41},
    )
    service, _ = make_service(FakeChatModel([first, last]))

    events = await collect(service.generate(REQUEST))

    done = events[-1]
    assert isinstance(done, DoneEvent)
    assert done.usage == {"input_tokens": 900, "output_tokens": 42, "total_tokens": 942}


async def test_each_delta_is_forwarded_before_the_next_chunk_exists() -> None:
    gate = Gate()
    model = FakeChatModel([text("root = "), gate, text("Panel()")])
    service, _ = make_service(model)
    seen: list[StreamEvent] = []

    async def consume() -> None:
        async for event in service.generate(REQUEST):
            seen.append(event)

    task = asyncio.create_task(consume())
    await wait_until(lambda: len(seen) == 2)
    assert kinds(seen) == ["StartEvent", "DeltaEvent"]  # delivered while the model is blocked
    assert model.finished == 0
    gate.open()
    await task
    assert kinds(seen) == ["StartEvent", "DeltaEvent", "DeltaEvent", "DoneEvent"]


# -- text extraction -------------------------------------------------------------------------

TOOL_CHUNK = AIMessageChunk(
    content="",
    tool_call_chunks=[tool_call_chunk(name="deploy", args='{"path": "C:/', id="t1", index=0)],
)
THINKING = {"type": "thinking", "thinking": "plan: use a Row", "index": 0}
REASONING = {"type": "reasoning", "reasoning": "step one", "index": 0}
TOOL_USE: dict[str, object] = {
    "type": "tool_use",
    "id": "t1",
    "name": "deploy",
    "input": {},
    "index": 1,
}
TOOL_JSON = {"type": "input_json_delta", "partial_json": '{"path": "C:/', "index": 1}
V1_TOOL = {"type": "tool_call_chunk", "id": "t1", "name": "deploy", "args": '{"a":', "index": 1}


@pytest.mark.parametrize(
    ("chunk", "expected"),
    [
        (text("root = "), "root = "),
        (text(""), ""),
        (blocks({"type": "text", "text": "root", "index": 0}), "root"),
        (blocks("plain", {"type": "text", "text": " text"}), "plain text"),
        (blocks(THINKING), ""),
        (blocks(REASONING), ""),
        (blocks(TOOL_USE), ""),
        (blocks(TOOL_JSON), ""),
        (blocks(V1_TOOL), ""),
        (blocks(THINKING, {"type": "text", "text": "x = 1"}, TOOL_JSON), "x = 1"),
        (blocks({"type": "text", "text": 5}), ""),
        (blocks({"text": "no type"}), ""),
        (TOOL_CHUNK, ""),
        (AIMessageChunk(content="", additional_kwargs={"reasoning_content": "hidden"}), ""),
    ],
)
def test_extract_text_takes_only_assistant_text(chunk: AIMessageChunk, expected: str) -> None:
    assert extract_text(chunk) == expected
    assert extract_text(chunk) == str(chunk.text)  # the same rule as LangChain's own accessor


async def test_tool_call_and_reasoning_chunks_never_become_deltas() -> None:
    model = FakeChatModel(
        [
            blocks(THINKING),
            blocks({"type": "text", "text": 'root = Panel("A", [])'}),
            blocks(TOOL_USE),
            blocks(TOOL_JSON),
            TOOL_CHUNK,
            blocks(REASONING, {"type": "text", "text": "\n"}),
            text(""),
        ]
    )
    service, _ = make_service(model)

    events = await collect(service.generate(REQUEST))

    deltas = [event for event in events if isinstance(event, DeltaEvent)]
    assert deltas == [DeltaEvent(0, 'root = Panel("A", [])'), DeltaEvent(1, "\n")]
    assert kinds(events) == ["StartEvent", "DeltaEvent", "DeltaEvent", "DoneEvent"]
    everything = "".join(str(event) for event in events)
    for leaked in ("plan: use a Row", "step one", "deploy", "C:/"):
        assert leaked not in everything


async def test_real_langchain_astream_pipeline_gives_the_same_deltas() -> None:
    model = ScriptedLangChainModel(
        chunks=[
            blocks(THINKING),
            blocks({"type": "text", "text": "root = ", "index": 1}),
            TOOL_CHUNK,
            blocks({"type": "text", "text": "Panel()", "index": 1}),
        ]
    )
    service, _ = make_service(model)

    events = await collect(service.generate(REQUEST))

    # LangChain appends an empty chunk_position="last" chunk; it must not become a delta.
    assert events[1:-1] == [DeltaEvent(0, "root = "), DeltaEvent(1, "Panel()")]
    assert isinstance(events[-1], DoneEvent)


# -- cancellation ----------------------------------------------------------------------------


async def test_closing_the_stream_after_a_delta_closes_the_upstream_call() -> None:
    model = FakeChatModel([text("root = "), text("Panel()"), text("\nmore")])
    service, _ = make_service(model)

    events = service.generate(REQUEST)
    assert isinstance(await anext(events), StartEvent)
    assert isinstance(await anext(events), DeltaEvent)
    await events.aclose()

    assert model.started == 1
    assert model.finished == 1  # the upstream generator was closed, not left to the GC
    assert model.exhausted == 0


async def test_cancelling_while_waiting_for_the_model_cancels_the_upstream_call(
    caplog: pytest.LogCaptureFixture,
) -> None:
    model = FakeChatModel([text("root = "), Gate(), text("never sent")])
    service, _ = make_service(model)
    seen: list[StreamEvent] = []

    async def consume() -> None:
        async for event in service.generate(REQUEST):
            seen.append(event)

    with caplog.at_level(logging.INFO, logger="framecraft.generation"):
        task = asyncio.create_task(consume())
        await wait_until(lambda: len(seen) == 2)
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task

    assert model.cancelled == 1 and model.finished == 1 and model.exhausted == 0
    assert kinds(seen) == ["StartEvent", "DeltaEvent"]  # no done, no error: the client left
    assert "outcome=cancelled" in caplog.text


# -- errors before any output ----------------------------------------------------------------


async def test_error_before_output_is_retried_and_then_succeeds() -> None:
    model = FakeChatModel([ProviderError(503)], [text("root = Panel()")])
    service, _ = make_service(model)

    events = await collect(service.generate(REQUEST))

    assert model.started == 2
    assert kinds(events) == ["StartEvent", "DeltaEvent", "DoneEvent"]
    assert events[1] == DeltaEvent(0, "root = Panel()")


async def test_reasoning_only_chunks_do_not_end_the_retry_window() -> None:
    model = FakeChatModel([blocks(THINKING), ProviderError(529)], [text("root = Panel()")])
    service, _ = make_service(model)

    events = await collect(service.generate(REQUEST))

    assert model.started == 2
    assert [e for e in events if isinstance(e, DeltaEvent)] == [DeltaEvent(0, "root = Panel()")]


async def test_error_before_output_gives_one_error_event_when_retries_run_out() -> None:
    model = FakeChatModel([ProviderError(503)])
    service, _ = make_service(model)

    events = await collect(service.generate(REQUEST))

    assert model.started == 2  # one retry, then give up
    assert kinds(events) == ["StartEvent", "ErrorEvent"]
    assert events[-1] == ErrorEvent(
        "provider_unavailable", "The model provider is having trouble. Try again shortly."
    )


async def test_auth_errors_are_not_retried() -> None:
    model = FakeChatModel([ProviderError(401)])
    service, _ = make_service(model)

    events = await collect(service.generate(REQUEST))

    assert model.started == 1
    error = events[-1]
    assert isinstance(error, ErrorEvent) and error.code == "provider_auth"


# -- errors after output ---------------------------------------------------------------------


async def test_error_after_output_is_not_retried_and_not_spliced(
    caplog: pytest.LogCaptureFixture,
) -> None:
    model = FakeChatModel(
        [text('root = Panel("A", [x])'), ProviderError(503)],
        [text("root = Panel() from a second attempt")],
    )
    service, _ = make_service(model)

    with caplog.at_level(logging.INFO, logger="framecraft.generation"):
        events = await collect(service.generate(REQUEST))

    assert model.started == 1  # no second attempt after text was emitted
    assert events[1:] == [
        DeltaEvent(0, 'root = Panel("A", [x])'),
        ErrorEvent(
            "provider_unavailable", "The model provider is having trouble. Try again shortly."
        ),
    ]
    assert "sk-live-SECRET" not in "".join(str(event) for event in events)
    assert "sk-live-SECRET" not in caplog.text
    assert "outcome=provider_unavailable failure=ProviderError" in caplog.text


@pytest.mark.parametrize(
    ("exc", "code", "retryable"),
    [
        (ProviderError(401), "provider_auth", False),
        (ProviderError(403), "provider_auth", False),
        (ProviderError(404), "model_not_found", False),
        (ProviderError(400), "provider_rejected", False),
        (ProviderError(429), "rate_limited", True),
        (ProviderError(500), "provider_unavailable", True),
        (ProviderError(529), "provider_unavailable", True),
        (TimeoutError("read timed out after key=abc"), "timeout", True),
        (ConnectionResetError("peer reset"), "provider_unreachable", True),
        (type("APIConnectionError", (Exception,), {})(), "provider_unreachable", True),
        (type("RateLimitError", (Exception,), {})(), "rate_limited", True),
        (type("AuthenticationError", (Exception,), {})(), "provider_auth", False),
        (RuntimeError("boom"), "generation_failed", False),
    ],
)
def test_classify_exception_is_safe(exc: Exception, code: str, retryable: bool) -> None:
    failure = classify_exception(exc)
    assert (failure.code, failure.retryable) == (code, retryable)
    assert failure.failure_class == type(exc).__name__
    for secret in ("SECRET", "key=abc", "peer reset", "boom"):
        assert secret not in failure.message


# -- caps and timeouts -----------------------------------------------------------------------


async def test_output_cap_stops_the_stream_with_an_error_event() -> None:
    model = FakeChatModel([text("a" * 40), text("b" * 40), text("c" * 40), text("d" * 40)])
    service, _ = make_service(model, limits=GenerationLimits(max_output_bytes=100))

    events = await collect(service.generate(REQUEST))

    assert events[1:] == [
        DeltaEvent(0, "a" * 40),
        DeltaEvent(1, "b" * 40),
        ErrorEvent("output_too_large", "The generated definition is larger than the allowed size."),
    ]
    assert model.started == 1 and model.finished == 1 and model.exhausted == 0


async def test_output_cap_counts_utf8_bytes() -> None:
    service, _ = make_service(
        FakeChatModel([text("\u77ff" * 3), text("\u77ff")]),
        limits=GenerationLimits(max_output_bytes=10),
    )
    events = await collect(service.generate(REQUEST))
    assert kinds(events) == ["StartEvent", "DeltaEvent", "ErrorEvent"]


def test_prompt_and_source_caps_reject_before_any_model_is_built() -> None:
    service, factory = make_service(FakeChatModel([text("x")]))
    cases = [
        (GenerationRequest("   "), "invalid_prompt", 422),
        (GenerationRequest("p" * 4001), "prompt_too_long", 413),
        (GenerationRequest("ok", "s" * (config.MAX_SOURCE_BYTES + 1)), "source_too_large", 413),
        (
            GenerationRequest("ok", "\u77ff" * (config.MAX_SOURCE_BYTES // 3 + 1)),
            "source_too_large",
            413,
        ),
    ]
    for request, code, status in cases:
        with pytest.raises(GenerationRejected) as caught:
            service.prepare(request)
        assert (caught.value.code, caught.value.status) == (code, status)
    assert factory.requests == []
    service.prepare(GenerationRequest("p" * 4000, "s" * config.MAX_SOURCE_BYTES))


async def test_a_model_that_never_answers_times_out_cleanly() -> None:
    model = FakeChatModel([Gate()])
    limits = GenerationLimits(first_chunk_timeout_seconds=0.02, total_timeout_seconds=1.0)
    service, _ = make_service(model, limits=limits)

    events = await collect(service.generate(REQUEST))

    assert model.started == 2 and model.cancelled == 2  # retried once, both calls cancelled
    assert events[-1] == ErrorEvent("timeout", "The model took too long to answer. Try again.")


async def test_a_stall_after_output_times_out_without_a_retry() -> None:
    model = FakeChatModel([text("root = "), Gate()])
    limits = GenerationLimits(idle_timeout_seconds=0.02, total_timeout_seconds=1.0)
    service, _ = make_service(model, limits=limits)

    events = await collect(service.generate(REQUEST))

    assert model.started == 1 and model.cancelled == 1
    assert kinds(events) == ["StartEvent", "DeltaEvent", "ErrorEvent"]


async def test_no_text_at_all_is_an_error_not_an_empty_done() -> None:
    service, _ = make_service(FakeChatModel([blocks(THINKING), TOOL_CHUNK]))
    events = await collect(service.generate(REQUEST))
    assert kinds(events) == ["StartEvent", "ErrorEvent"]
    assert isinstance(events[-1], ErrorEvent) and events[-1].code == "empty_response"


@pytest.mark.parametrize("metadata", [{"stop_reason": "max_tokens"}, {"finish_reason": "length"}])
async def test_running_out_of_output_tokens_is_an_error(metadata: dict[str, str]) -> None:
    last = AIMessageChunk(content="", response_metadata=dict(metadata))
    service, _ = make_service(FakeChatModel([text('root = Panel("A", [x'), last]))
    events = await collect(service.generate(REQUEST))
    assert kinds(events) == ["StartEvent", "DeltaEvent", "ErrorEvent"]
    assert isinstance(events[-1], ErrorEvent) and events[-1].code == "output_truncated"


# -- model allowlist and configuration -------------------------------------------------------


@pytest.mark.parametrize("requested", [None, "", DEFAULT_MODEL_ALIAS])
async def test_no_model_id_means_the_configured_default(requested: str | None) -> None:
    service, factory = make_service(FakeChatModel([text("root = Panel()")]))
    events = await collect(service.generate(GenerationRequest("x", None, requested)))
    assert isinstance(events[0], StartEvent) and events[0].model_id == MODEL_A
    assert factory.requests[0][0] == MODEL_A


async def test_an_allowlisted_model_can_be_requested() -> None:
    service, factory = make_service(FakeChatModel([text("root = Panel()")]))
    events = await collect(service.generate(GenerationRequest("x", None, MODEL_B)))
    assert isinstance(events[0], StartEvent) and events[0].model_id == MODEL_B
    assert factory.requests[0][0] == MODEL_B


@pytest.mark.parametrize(
    "requested",
    [
        "anthropic:claude-other",
        "openai:gpt-test-b ; rm",
        "claude-test-a",
        "ANTHROPIC:claude-test-a",
    ],
)
async def test_models_off_the_allowlist_are_refused(requested: str) -> None:
    model = FakeChatModel([text("root = Panel()")])
    service, factory = make_service(model)

    with pytest.raises(GenerationRejected) as caught:
        service.prepare(GenerationRequest("x", None, requested))
    assert (caught.value.code, caught.value.status) == ("model_not_allowed", 400)

    events = await collect(service.generate(GenerationRequest("x", None, requested)))
    assert kinds(events) == ["ErrorEvent"]
    assert factory.requests == [] and model.started == 0


def test_settings_from_env_reads_default_allowlist_and_keys() -> None:
    settings = ModelSettings.from_env(
        {
            "FRAMECRAFT_MODEL": "anthropic:claude-x",
            "FRAMECRAFT_MODELS": " anthropic:claude-x, openai:gpt-y ,, not a model id,openai:gpt-y",
            "ANTHROPIC_API_KEY": "test-key",
            "OPENAI_API_KEY": "   ",
        }
    )
    assert settings.default_model == "anthropic:claude-x"
    assert settings.allowed == ("anthropic:claude-x", "openai:gpt-y")
    assert settings.providers_with_key == frozenset({"anthropic"})
    assert settings.usable() == ("anthropic:claude-x",)
    assert [option.id for option in settings.options()] == ["anthropic:claude-x"]
    assert settings.langsmith is False


def test_settings_default_falls_back_to_a_usable_model() -> None:
    settings = ModelSettings.from_env(
        {
            "FRAMECRAFT_MODEL": "anthropic:claude-x",
            "FRAMECRAFT_MODELS": "anthropic:claude-x,openai:gpt-y",
            "OPENAI_API_KEY": "test-key",
        }
    )
    assert settings.effective_default() == "openai:gpt-y"
    only_list = ModelSettings.from_env({"FRAMECRAFT_MODELS": "openai:gpt-y"})
    assert only_list.default_model == "openai:gpt-y"
    assert only_list.effective_default() is None  # no key


@pytest.mark.parametrize(
    "env",
    [
        {},
        {"FRAMECRAFT_MODEL": "anthropic:claude-x"},
        {"ANTHROPIC_API_KEY": "test-key"},
        {"FRAMECRAFT_MODEL": "anthropic:claude-x", "OPENAI_API_KEY": "test-key"},
        {"FRAMECRAFT_MODEL": "ollama:llama", "ANTHROPIC_API_KEY": "test-key"},
    ],
)
async def test_missing_model_or_key_means_generation_is_cleanly_unavailable(
    env: dict[str, str],
) -> None:
    model = FakeChatModel([text("root = Panel()")])
    service, factory = make_service(model, settings=ModelSettings.from_env(env))

    assert service.available is False
    assert service.models() == [] and service.default_model() is None
    with pytest.raises(GenerationRejected) as caught:
        service.prepare(REQUEST)
    assert (caught.value.code, caught.value.status) == ("generation_unavailable", 503)
    events = await collect(service.generate(REQUEST))
    assert kinds(events) == ["ErrorEvent"]
    assert isinstance(events[0], ErrorEvent) and events[0].code == "generation_unavailable"
    assert factory.requests == [] and model.started == 0


def test_a_model_that_cannot_be_built_is_unavailable_without_leaking_why(
    caplog: pytest.LogCaptureFixture,
) -> None:
    def broken_factory(model_id: str, *, max_tokens: int, timeout: float) -> FakeChatModel:
        raise ValueError("api_key sk-live-SECRET is malformed")

    service = GenerationService(SETTINGS, model_factory=broken_factory, library=LIBRARY)
    with (
        caplog.at_level(logging.INFO, logger="framecraft.generation"),
        pytest.raises(GenerationRejected) as caught,
    ):
        service.prepare(REQUEST)
    assert caught.value.code == "generation_unavailable"
    assert "SECRET" not in caught.value.message and "SECRET" not in caplog.text


@pytest.mark.parametrize(
    ("model_id", "key_name", "class_name"),
    [
        ("anthropic:claude-test", "ANTHROPIC_API_KEY", "ChatAnthropic"),
        ("openai:gpt-test", "OPENAI_API_KEY", "ChatOpenAI"),
        ("openrouter:deepseek/deepseek-test", "OPENROUTER_API_KEY", "ChatOpenAI"),
    ],
)
def test_default_factory_builds_a_bounded_provider_model_without_calling_it(
    monkeypatch: pytest.MonkeyPatch, model_id: str, key_name: str, class_name: str
) -> None:
    monkeypatch.setenv(key_name, "test-key-not-real")
    model = default_model_factory(model_id, max_tokens=321, timeout=12.5)
    assert type(model).__name__ == class_name
    assert getattr(model, "max_tokens", None) == 321
    assert getattr(model, "max_retries", None) == 0
    timeouts = {
        getattr(model, name, None) for name in ("default_request_timeout", "request_timeout")
    }
    assert 12.5 in timeouts


def test_openrouter_models_use_the_openrouter_endpoint_and_key(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv("OPENROUTER_API_KEY", "test-openrouter-key-not-real")
    monkeypatch.setenv("OPENAI_API_KEY", "test-openai-key-not-real")
    model = default_model_factory("openrouter:deepseek/deepseek-test", max_tokens=64, timeout=5.0)
    assert getattr(model, "model_name", None) == "deepseek/deepseek-test"
    assert str(getattr(model, "openai_api_base", "")).startswith("https://openrouter.ai/api/v1")
    secret = getattr(model, "openai_api_key", None)
    assert secret is not None
    assert secret.get_secret_value() == "test-openrouter-key-not-real"
    assert "test-openrouter-key-not-real" not in repr(model)


def test_built_in_default_model_applies_only_when_nothing_is_configured() -> None:
    bare = ModelSettings.from_env(with_default_model({"OPENROUTER_API_KEY": "k"}))
    assert bare.effective_default() == config.DEFAULT_MODEL
    assert bare.options()[0].id == config.DEFAULT_MODEL

    no_key = ModelSettings.from_env(with_default_model({}))
    assert no_key.effective_default() is None

    chosen = {"FRAMECRAFT_MODEL": "anthropic:claude-x", "OPENROUTER_API_KEY": "k"}
    assert with_default_model(chosen) is chosen
    listed = {"FRAMECRAFT_MODELS": "openai:gpt-y"}
    assert with_default_model(listed) is listed


# -- logging and tracing ---------------------------------------------------------------------


async def test_log_line_has_metadata_and_no_prompt_or_output(
    caplog: pytest.LogCaptureFixture,
) -> None:
    service, _ = make_service(FakeChatModel([text("root = Panel(SECRETOUTPUT)")]))
    request = GenerationRequest("my SECRETPROMPT", "root = SECRETSOURCE()")

    with caplog.at_level(logging.INFO, logger="framecraft.generation"):
        events = await collect(service.generate(request))

    start = events[0]
    assert isinstance(start, StartEvent)
    (line,) = [record.getMessage() for record in caplog.records if "request_id=" in record.message]
    assert f"request_id={start.request_id}" in line
    assert f"model={MODEL_A}" in line
    assert "outcome=ok" in line and "attempts=1" in line and "deltas=1" in line
    for secret in ("SECRETPROMPT", "SECRETSOURCE", "SECRETOUTPUT"):
        assert secret not in caplog.text


def test_tracing_is_forced_off_unless_opted_in(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("LANGSMITH_TRACING", "true")
    monkeypatch.setenv("LANGCHAIN_TRACING_V2", "true")
    make_service(FakeChatModel([text("x")]))
    # langsmith's own check (its signature is only partly typed, hence the lookup by name).
    tracing_is_enabled: Callable[[], object] = vars(langsmith.utils)["tracing_is_enabled"]
    assert tracing_is_enabled() is False


def test_langsmith_needs_the_flag_and_a_key() -> None:
    flag_only = ModelSettings.from_env({"FRAMECRAFT_LANGSMITH": "1"})
    key_only = ModelSettings.from_env({"LANGSMITH_API_KEY": "test-key"})
    both = ModelSettings.from_env({"FRAMECRAFT_LANGSMITH": "1", "LANGSMITH_API_KEY": "test-key"})
    assert (flag_only.langsmith, key_only.langsmith, both.langsmith) == (False, False, True)
