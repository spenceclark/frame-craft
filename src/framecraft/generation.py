"""The LangChain generation path: request in, typed stream events out.

``GenerationService.prepare`` checks a request (caps, model allowlist, availability) and
raises ``GenerationRejected`` before anything streams. ``GenerationService.stream`` then
calls the chat model with ``astream`` and yields ``start``, ``delta`` ... and one ``done``
or ``error`` event (see ``framecraft.stream``).

Rules this module keeps:

- Only assistant text becomes a delta. Tool-call arguments, reasoning or thinking blocks
  and metadata never do.
- Every delta is forwarded as soon as it arrives.
- A failed call is retried only while no delta has been emitted. After the first delta a
  failure ends the stream with an ``error`` event; attempts are never spliced together.
- Closing or cancelling the stream closes the provider call.
- Error events and log lines never carry provider text, exception text, keys, the prompt
  or the generated source. One log line per request has the request id, model id, timing,
  token usage and failure class.

The chat model comes from a ``ChatModelFactory``. Production uses ``init_chat_model``;
tests pass a fake with deterministic chunks.
"""

from __future__ import annotations

import asyncio
import logging
import os
import re
import time
import uuid
from collections.abc import (
    AsyncGenerator,
    AsyncIterator,
    Awaitable,
    Callable,
    Mapping,
    MutableMapping,
    Sequence,
)
from dataclasses import dataclass, field
from typing import Final, Protocol

import langsmith
from dotenv import load_dotenv
from langchain.chat_models import init_chat_model
from langchain_core.language_models import BaseChatModel
from langchain_core.messages import AIMessageChunk, BaseMessage, HumanMessage, SystemMessage
from langchain_core.messages.ai import UsageMetadata, add_usage
from langchain_core.runnables import RunnableConfig

from framecraft import config, gamedata, prompts
from framecraft.stream import (
    DeltaEvent,
    DoneEvent,
    ErrorEvent,
    StartEvent,
    StreamEvent,
    aclose_if_possible,
)

__all__ = [
    "DEFAULT_MODEL_ALIAS",
    "ENV_LANGSMITH",
    "BriefBuilder",
    "ChatModel",
    "ChatModelFactory",
    "Failure",
    "GenerationLimits",
    "GenerationRejected",
    "GenerationRequest",
    "GenerationService",
    "ModelOption",
    "ModelSettings",
    "PreparedGeneration",
    "classify_exception",
    "configure_tracing",
    "default_model_factory",
    "extract_text",
    "load_environment",
]

logger = logging.getLogger("framecraft.generation")

DEFAULT_MODEL_ALIAS: Final = "configured-default"
ENV_LANGSMITH: Final = "FRAMECRAFT_LANGSMITH"
_MODEL_ID: Final = re.compile(r"^[a-z][a-z0-9_]*:[A-Za-z0-9][A-Za-z0-9._:/@-]*$")
_MAX_MODEL_ID_CHARS: Final = 120
_MAX_ALLOWED_MODELS: Final = 16
# OpenRouter speaks the OpenAI chat completions protocol, so it runs on langchain-openai.
OPENROUTER_KEY: Final = "OPENROUTER_API_KEY"
OPENROUTER_BASE_URL: Final = "https://openrouter.ai/api/v1"
# Providers whose LangChain integration is installed, and the key each one needs.
_PROVIDER_KEYS: Final[Mapping[str, tuple[str, ...]]] = {
    "anthropic": ("ANTHROPIC_API_KEY",),
    "openai": ("OPENAI_API_KEY",),
    "openrouter": (OPENROUTER_KEY,),
}
_TRACING_ENV: Final = (
    "LANGSMITH_TRACING",
    "LANGSMITH_TRACING_V2",
    "LANGCHAIN_TRACING",
    "LANGCHAIN_TRACING_V2",
)
_LANGSMITH_KEYS: Final = ("LANGSMITH_API_KEY", "LANGCHAIN_API_KEY")
_TRUNCATED_REASONS: Final = frozenset({"max_tokens", "length", "model_context_window_exceeded"})


# -- configuration ---------------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class GenerationLimits:
    """Caps and timeouts for one generation. Engineering defaults, adjustable in tests."""

    max_prompt_chars: int = prompts.MAX_PROMPT_CHARS
    max_source_bytes: int = config.MAX_SOURCE_BYTES
    max_output_bytes: int = config.MAX_SOURCE_BYTES
    max_output_tokens: int = 4096
    request_timeout_seconds: float = 60.0
    first_chunk_timeout_seconds: float = 45.0
    idle_timeout_seconds: float = 30.0
    total_timeout_seconds: float = 120.0
    max_attempts: int = 2
    retry_backoff_seconds: float = 0.5


@dataclass(frozen=True, slots=True)
class ModelOption:
    """One model Studio may pick."""

    id: str
    label: str


def _split_model_id(model_id: str) -> tuple[str, str]:
    provider, _, name = model_id.partition(":")
    return provider, name


def _valid_model_id(value: str) -> bool:
    return len(value) <= _MAX_MODEL_ID_CHARS and _MODEL_ID.fullmatch(value) is not None


@dataclass(frozen=True, slots=True)
class ModelSettings:
    """Which models may be requested, read once from the environment.

    ``allowed`` is the allowlist (``FRAMECRAFT_MODELS`` plus the default). A model is
    *usable* when it is allowed, its provider integration is installed and that provider's
    key is set. With no usable model the service runs in example mode.
    """

    default_model: str | None = None
    allowed: tuple[str, ...] = ()
    providers_with_key: frozenset[str] = frozenset()
    langsmith: bool = False

    @classmethod
    def from_env(cls, env: Mapping[str, str]) -> ModelSettings:
        """Read ``FRAMECRAFT_MODEL``, ``FRAMECRAFT_MODELS`` and provider keys from ``env``."""
        default = env.get(config.ENV_MODEL, "").strip()
        listed = [item.strip() for item in env.get(config.ENV_MODELS, "").split(",")]
        allowed: list[str] = []
        for model_id in [default, *listed]:
            if model_id and _valid_model_id(model_id) and model_id not in allowed:
                allowed.append(model_id)
        allowed = allowed[:_MAX_ALLOWED_MODELS]
        providers = frozenset(
            provider
            for provider, names in _PROVIDER_KEYS.items()
            if any(env.get(name, "").strip() for name in names)
        )
        tracing = env.get(ENV_LANGSMITH, "").strip() == "1" and any(
            env.get(name, "").strip() for name in _LANGSMITH_KEYS
        )
        chosen = default if default in allowed else (allowed[0] if allowed else None)
        return cls(
            default_model=chosen,
            allowed=tuple(allowed),
            providers_with_key=providers,
            langsmith=tracing,
        )

    def is_usable(self, model_id: str) -> bool:
        provider, _ = _split_model_id(model_id)
        return model_id in self.allowed and provider in self.providers_with_key

    def usable(self) -> tuple[str, ...]:
        return tuple(model_id for model_id in self.allowed if self.is_usable(model_id))

    def effective_default(self) -> str | None:
        """The configured default when usable, else the first usable model, else None."""
        if self.default_model is not None and self.is_usable(self.default_model):
            return self.default_model
        usable = self.usable()
        return usable[0] if usable else None

    def options(self) -> list[ModelOption]:
        out: list[ModelOption] = []
        for model_id in self.usable():
            provider, name = _split_model_id(model_id)
            out.append(ModelOption(id=model_id, label=f"{name} ({provider})"))
        return out


def configure_tracing(enabled: bool, environ: MutableMapping[str, str] | None = None) -> None:
    """Turn LangSmith tracing on only on request; otherwise force it off for this process."""
    target = os.environ if environ is None else environ
    for name in _TRACING_ENV:
        target[name] = "true" if enabled else "false"
    langsmith.configure(enabled=enabled)


def with_default_model(env: Mapping[str, str]) -> Mapping[str, str]:
    """``env`` with ``config.DEFAULT_MODEL`` filled in when no model is configured at all."""
    if env.get(config.ENV_MODEL, "").strip() or env.get(config.ENV_MODELS, "").strip():
        return env
    return {**env, config.ENV_MODEL: config.DEFAULT_MODEL}


def load_environment() -> ModelSettings:
    """Production configuration: load ``.env`` from the repo root, then read the settings.

    Values already in the process environment win over the file. Tracing is configured
    here, before the first LangChain call.
    """
    load_dotenv(config.REPO_ROOT / ".env", override=False)
    settings = ModelSettings.from_env(with_default_model(os.environ))
    if os.environ.get(ENV_LANGSMITH, "").strip() == "1" and not settings.langsmith:
        logger.warning("FRAMECRAFT_LANGSMITH=1 but no LangSmith key is set; tracing stays off")
    configure_tracing(settings.langsmith)
    return settings


# -- the model boundary ----------------------------------------------------------------------


class ChatModel(Protocol):
    """The one LangChain method generation needs. ``BaseChatModel`` satisfies it."""

    def astream(
        self, input: Sequence[BaseMessage], config: RunnableConfig | None = None
    ) -> AsyncIterator[AIMessageChunk]: ...


class ChatModelFactory(Protocol):
    """Builds the chat model for an allowlisted ``provider:model`` id."""

    def __call__(self, model_id: str, *, max_tokens: int, timeout: float) -> ChatModel: ...


def build_chat_model(
    model_id: str, *, max_tokens: int, timeout: float, max_retries: int
) -> BaseChatModel:
    """The LangChain chat model for a ``provider:model`` id, with bounded output and time.

    ``openrouter:<vendor>/<model>`` uses the OpenAI integration against OpenRouter's endpoint
    with ``OPENROUTER_API_KEY``. The key is read here and handed to the client only.
    """
    provider, name = _split_model_id(model_id)
    if provider == "openrouter":
        return init_chat_model(
            name,
            model_provider="openai",
            base_url=OPENROUTER_BASE_URL,
            api_key=os.environ.get(OPENROUTER_KEY, ""),
            stream_usage=True,
            max_tokens=max_tokens,
            timeout=timeout,
            max_retries=max_retries,
        )
    return init_chat_model(
        model_id, max_tokens=max_tokens, timeout=timeout, max_retries=max_retries
    )


def default_model_factory(model_id: str, *, max_tokens: int, timeout: float) -> ChatModel:
    """``build_chat_model`` without retries. Retries are done by the service."""
    return build_chat_model(model_id, max_tokens=max_tokens, timeout=timeout, max_retries=0)


def extract_text(chunk: AIMessageChunk) -> str:
    """The assistant text of one stream chunk, and nothing else.

    Content is a string (Chat Completions style) or a list of blocks. Only strings and
    ``{"type": "text"}`` blocks count. Thinking and reasoning blocks, tool-use blocks,
    partial tool-call JSON and anything in ``tool_call_chunks`` or metadata are ignored.
    """
    content = chunk.content
    if isinstance(content, str):
        return content
    parts: list[str] = []
    for block in content:
        if isinstance(block, str):
            parts.append(block)
            continue
        kind: object = block.get("type")
        text: object = block.get("text")
        if kind == "text" and isinstance(text, str):
            parts.append(text)
    return "".join(parts)


def _stop_reason(chunk: AIMessageChunk) -> str | None:
    metadata = chunk.response_metadata
    for key in ("stop_reason", "finish_reason"):
        value: object = metadata.get(key)
        if isinstance(value, str) and value:
            return value
    return None


def _usage_counts(usage: UsageMetadata | None) -> dict[str, int] | None:
    if usage is None:
        return None
    return {
        "input_tokens": usage["input_tokens"],
        "output_tokens": usage["output_tokens"],
        "total_tokens": usage["total_tokens"],
    }


# -- failures --------------------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class Failure:
    """A failed generation in safe words. ``failure_class`` is for the log only."""

    code: str
    message: str
    retryable: bool = False
    failure_class: str = ""

    def event(self) -> ErrorEvent:
        return ErrorEvent(code=self.code, message=self.message)


_TIMEOUT: Final = Failure("timeout", "The model took too long to answer. Try again.", True)
_AUTH: Final = Failure(
    "provider_auth",
    "The model provider rejected the configured API key. Check the key and restart the service.",
)
_RATE_LIMITED: Final = Failure(
    "rate_limited", "The model provider is rate limiting requests. Wait a moment.", True
)
_MODEL_NOT_FOUND: Final = Failure(
    "model_not_found", "The model provider does not know the configured model."
)
_PROVIDER_REJECTED: Final = Failure(
    "provider_rejected", "The model provider did not accept the request."
)
_PROVIDER_UNAVAILABLE: Final = Failure(
    "provider_unavailable", "The model provider is having trouble. Try again shortly.", True
)
_PROVIDER_UNREACHABLE: Final = Failure(
    "provider_unreachable", "The model provider could not be reached. Check the network.", True
)
_GENERATION_FAILED: Final = Failure("generation_failed", "Generation failed unexpectedly.")
_EMPTY: Final = Failure("empty_response", "The model returned no panel definition.")
_TRUNCATED: Final = Failure(
    "output_truncated", "The model ran out of output before the panel was finished."
)
_TOO_LARGE: Final = Failure(
    "output_too_large", "The generated definition is larger than the allowed size."
)

_TIMEOUT_NAMES: Final = frozenset({"APITimeoutError", "TimeoutException"})
_AUTH_NAMES: Final = frozenset({"AuthenticationError", "PermissionDeniedError"})
_REJECTED_NAMES: Final = frozenset({"BadRequestError", "UnprocessableEntityError"})
_UNAVAILABLE_NAMES: Final = frozenset({"InternalServerError", "OverloadedError"})
_UNREACHABLE_NAMES: Final = frozenset({"APIConnectionError", "TransportError"})


def classify_exception(exc: BaseException) -> Failure:
    """Map a provider or transport exception to a safe failure.

    Looks only at the exception's class names and an integer ``status_code``. The
    exception text is never read, so nothing from the provider can leak.
    """
    names = frozenset(cls.__name__ for cls in type(exc).__mro__)
    raw_status: object = getattr(exc, "status_code", None)
    status = raw_status if isinstance(raw_status, int) and not isinstance(raw_status, bool) else 0
    base: Failure
    if isinstance(exc, TimeoutError) or names & _TIMEOUT_NAMES or status in (408, 504):
        base = _TIMEOUT
    elif status in (401, 403) or names & _AUTH_NAMES:
        base = _AUTH
    elif status == 429 or "RateLimitError" in names:
        base = _RATE_LIMITED
    elif status == 404 or "NotFoundError" in names:
        base = _MODEL_NOT_FOUND
    elif status in (400, 413, 422) or names & _REJECTED_NAMES:
        base = _PROVIDER_REJECTED
    elif status >= 500 or names & _UNAVAILABLE_NAMES:
        base = _PROVIDER_UNAVAILABLE
    elif isinstance(exc, ConnectionError) or names & _UNREACHABLE_NAMES:
        base = _PROVIDER_UNREACHABLE
    else:
        base = _GENERATION_FAILED
    return Failure(base.code, base.message, base.retryable, type(exc).__name__)


class GenerationRejected(Exception):
    """The request was refused before any streaming. Maps to an HTTP error response."""

    def __init__(self, code: str, message: str, status: int) -> None:
        super().__init__(message)
        self.code = code
        self.message = message
        self.status = status


# -- requests --------------------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class GenerationRequest:
    prompt: str
    existing_source: str | None = None
    model_id: str | None = None
    use_assistant: bool = False


@dataclass(frozen=True, slots=True)
class PreparedGeneration:
    """An accepted request: the model is built and the user turn is validated."""

    request_id: str
    model_id: str
    model: ChatModel
    system_prompt: str
    request: GenerationRequest
    started: float


class BriefBuilder(Protocol):
    """The optional design assistant (``framecraft.agent``): request in, design brief out.

    Returns None when it has nothing to add. It may raise; generation then continues
    without a brief.
    """

    async def __call__(self, request: GenerationRequest, model_id: str) -> str | None: ...


@dataclass(slots=True)
class _Record:
    """What the log line reports about one request."""

    request_id: str
    model_id: str
    started: float
    outcome: str = "cancelled"
    failure_class: str = ""
    attempts: int = 0
    deltas: int = 0
    output_bytes: int = 0
    first_delta_ms: int | None = None
    assistant: str = "off"
    game_names: int = 0
    usage: UsageMetadata | None = field(default=None)


# -- the service -----------------------------------------------------------------------------


class GenerationService:
    """Owns the model settings, the system prompt and the streaming call."""

    def __init__(
        self,
        settings: ModelSettings,
        *,
        model_factory: ChatModelFactory = default_model_factory,
        library: prompts.PromptLibrary | None = None,
        limits: GenerationLimits | None = None,
        brief_builder: BriefBuilder | None = None,
        game_data: gamedata.GameData | None = None,
        sleep: Callable[[float], Awaitable[None]] = asyncio.sleep,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self.settings = settings
        self.limits = limits or GenerationLimits()
        self._factory = model_factory
        self._brief_builder = brief_builder
        self._game_data = game_data
        self._sleep = sleep
        self._clock = clock
        self._library_version = config.LIBRARY_VERSION
        self._system_prompt: str | None = None
        configure_tracing(settings.langsmith)
        try:
            loaded = library if library is not None else prompts.library_from_spec()
            self._system_prompt = prompts.build_system_prompt(loaded)
            self._library_version = loaded.version
        except (OSError, ValueError) as exc:
            # RegistryError, PromptError and JSON errors are ValueErrors.
            logger.warning("generation disabled: library prompt failed (%s)", type(exc).__name__)

    # -- state for /health and /api/models ---------------------------------------------------

    @property
    def available(self) -> bool:
        """True when a real model call can be made (a usable model and a prompt)."""
        return self._system_prompt is not None and self.settings.effective_default() is not None

    @property
    def library_version(self) -> str:
        return self._library_version

    @property
    def system_prompt(self) -> str | None:
        return self._system_prompt

    def models(self) -> list[ModelOption]:
        return self.settings.options() if self._system_prompt is not None else []

    def default_model(self) -> str | None:
        return self.settings.effective_default() if self._system_prompt is not None else None

    # -- request checks ----------------------------------------------------------------------

    def resolve_model(self, model_id: str | None) -> str:
        """The model to use for a requested id. Only allowlisted ids pass."""
        wanted = (model_id or "").strip()
        if wanted and wanted != DEFAULT_MODEL_ALIAS:
            if wanted not in self.settings.allowed:
                raise GenerationRejected(
                    "model_not_allowed", "That model is not on the configured allowlist.", 400
                )
            if not self.settings.is_usable(wanted):
                raise GenerationRejected(
                    "generation_unavailable",
                    "Generation is unavailable: no API key is configured for that model.",
                    503,
                )
            return wanted
        chosen = self.settings.effective_default()
        if chosen is None:
            raise GenerationRejected(
                "generation_unavailable",
                "Generation is unavailable: no model and API key are configured. "
                "Examples still work.",
                503,
            )
        return chosen

    def prepare(self, request: GenerationRequest) -> PreparedGeneration:
        """Validate a request and build its model. Raises ``GenerationRejected``."""
        started = self._clock()
        limits = self.limits
        prompt = request.prompt.strip()
        if not prompt:
            raise GenerationRejected("invalid_prompt", "Describe the panel you want.", 422)
        if len(prompt) > limits.max_prompt_chars:
            raise GenerationRejected(
                "prompt_too_long",
                f"The request is longer than {limits.max_prompt_chars} characters.",
                413,
            )
        source = request.existing_source
        if source is not None and len(source.encode("utf-8")) > limits.max_source_bytes:
            raise GenerationRejected(
                "source_too_large",
                f"The current definition is larger than {limits.max_source_bytes} bytes.",
                413,
            )
        if self._system_prompt is None:
            raise GenerationRejected(
                "generation_unavailable",
                "Generation is unavailable: the component library could not be loaded.",
                503,
            )
        model_id = self.resolve_model(request.model_id)
        try:
            prompts.build_user_message(prompt, source)
        except prompts.PromptError:
            raise GenerationRejected(
                "invalid_prompt", "The request could not be used.", 422
            ) from None
        try:
            model = self._factory(
                model_id,
                max_tokens=limits.max_output_tokens,
                timeout=limits.request_timeout_seconds,
            )
        except Exception as exc:
            logger.warning(
                "generate model=%s outcome=model_setup_failed failure=%s",
                model_id,
                type(exc).__name__,
            )
            raise GenerationRejected(
                "generation_unavailable",
                "Generation is unavailable: the configured model could not be set up.",
                503,
            ) from None
        return PreparedGeneration(
            request_id=uuid.uuid4().hex,
            model_id=model_id,
            model=model,
            system_prompt=self._system_prompt,
            request=GenerationRequest(prompt, source, request.model_id, request.use_assistant),
            started=started,
        )

    # -- streaming ---------------------------------------------------------------------------

    async def generate(self, request: GenerationRequest) -> AsyncGenerator[StreamEvent]:
        """``prepare`` then ``stream``. A rejected request becomes a single error event."""
        try:
            prepared = self.prepare(request)
        except GenerationRejected as rejected:
            yield ErrorEvent(code=rejected.code, message=rejected.message)
            return
        events = self.stream(prepared)
        try:
            async for event in events:
                yield event
        finally:
            await aclose_if_possible(events)

    async def stream(self, prepared: PreparedGeneration) -> AsyncGenerator[StreamEvent]:
        """Run one accepted generation. Ends with exactly one ``done`` or ``error`` event."""
        record = _Record(prepared.request_id, prepared.model_id, prepared.started)
        try:
            yield StartEvent(prepared.request_id, self._library_version, prepared.model_id)
            messages = await self._messages(prepared, record)
            failure: Failure | None = None
            stop_reason: str | None = None
            deadline = prepared.started + self.limits.total_timeout_seconds
            while True:
                record.attempts += 1
                record.usage = None
                failure = None
                stop_reason = None
                waited_for_first = False
                upstream = prepared.model.astream(messages, _run_config(prepared))
                try:
                    while True:
                        idle = (
                            self.limits.idle_timeout_seconds
                            if waited_for_first
                            else self.limits.first_chunk_timeout_seconds
                        )
                        remaining = min(idle, deadline - self._clock())
                        if remaining <= 0:
                            raise TimeoutError
                        try:
                            chunk = await asyncio.wait_for(anext(upstream), remaining)
                        except StopAsyncIteration:
                            break
                        waited_for_first = True
                        if chunk.usage_metadata is not None:
                            record.usage = add_usage(record.usage, chunk.usage_metadata)
                        stop_reason = _stop_reason(chunk) or stop_reason
                        text = extract_text(chunk)
                        if not text:
                            continue
                        size = len(text.encode("utf-8"))
                        if record.output_bytes + size > self.limits.max_output_bytes:
                            failure = _TOO_LARGE
                            break
                        if record.first_delta_ms is None:
                            record.first_delta_ms = self._elapsed_ms(prepared.started)
                        record.output_bytes += size
                        yield DeltaEvent(seq=record.deltas, text=text)
                        record.deltas += 1
                except Exception as exc:  # provider and transport errors, at one boundary
                    failure = classify_exception(exc)
                finally:
                    await aclose_if_possible(upstream)
                retry = (
                    failure is not None
                    and failure.retryable
                    and record.deltas == 0
                    and record.attempts < self.limits.max_attempts
                    and self._clock() < deadline
                )
                if not retry:
                    break
                await self._sleep(self.limits.retry_backoff_seconds * record.attempts)
            if failure is None and record.deltas == 0:
                failure = _EMPTY
            if failure is None and stop_reason in _TRUNCATED_REASONS:
                failure = _TRUNCATED
            if failure is not None:
                record.outcome = failure.code
                record.failure_class = failure.failure_class or failure.code
                yield failure.event()
                return
            record.outcome = "ok"
            timings = {"total_ms": self._elapsed_ms(prepared.started)}
            if record.first_delta_ms is not None:
                timings["first_delta_ms"] = record.first_delta_ms
            yield DoneEvent(prepared.request_id, _usage_counts(record.usage), timings)
        finally:
            self._log(record)

    async def _messages(self, prepared: PreparedGeneration, record: _Record) -> list[BaseMessage]:
        """The system and user messages; the user turn gains a design brief when asked."""
        request = prepared.request
        brief: str | None = None
        if request.use_assistant and self._brief_builder is not None:
            try:
                brief = await self._brief_builder(request, prepared.model_id)
                record.assistant = "used" if brief else "empty"
            except Exception as exc:  # the assistant is optional: generation goes on without it
                record.assistant = f"failed:{type(exc).__name__}"
        names = self._game_data.block(request.prompt) if self._game_data else None
        record.game_names = names.count("\n") + 1 if names else 0
        user = prompts.build_user_message(request.prompt, request.existing_source, brief, names)
        return [SystemMessage(content=prepared.system_prompt), HumanMessage(content=user)]

    def _elapsed_ms(self, started: float) -> int:
        return max(0, round((self._clock() - started) * 1000))

    def _log(self, record: _Record) -> None:
        usage = _usage_counts(record.usage) or {}
        logger.info(
            "generate request_id=%s model=%s outcome=%s failure=%s attempts=%d deltas=%d "
            "output_bytes=%d first_delta_ms=%s total_ms=%d input_tokens=%s output_tokens=%s "
            "assistant=%s",
            record.request_id,
            record.model_id,
            record.outcome,
            record.failure_class or "-",
            record.attempts,
            record.deltas,
            record.output_bytes,
            "-" if record.first_delta_ms is None else record.first_delta_ms,
            self._elapsed_ms(record.started),
            usage.get("input_tokens", "-"),
            usage.get("output_tokens", "-"),
            record.assistant,
        )


def _run_config(prepared: PreparedGeneration) -> RunnableConfig:
    # Metadata only: nothing from the prompt or the character goes into run names or tags.
    return {"run_name": "framecraft-generate", "metadata": {"request_id": prepared.request_id}}
