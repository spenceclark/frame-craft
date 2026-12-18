"""Fake chat models and helpers for the generation tests. No provider, no key, no network."""

from __future__ import annotations

import asyncio
from collections.abc import AsyncIterator, Callable, Mapping, Sequence
from dataclasses import dataclass, field
from typing import Any

from langchain_core.callbacks import AsyncCallbackManagerForLLMRun, CallbackManagerForLLMRun
from langchain_core.language_models import BaseChatModel, LanguageModelInput
from langchain_core.messages import AIMessage, AIMessageChunk, BaseMessage, ToolCall
from langchain_core.outputs import ChatGeneration, ChatGenerationChunk, ChatResult
from langchain_core.runnables import Runnable, RunnableConfig
from langchain_core.tools import BaseTool
from pydantic import Field

from framecraft.generation import (
    ChatModel,
    GenerationLimits,
    GenerationService,
    ModelSettings,
)
from framecraft.prompts import ComponentGroup, PromptLibrary, build_library
from framecraft.stream import StreamEvent

MODEL_A = "anthropic:claude-test-a"
MODEL_B = "openai:gpt-test-b"

SETTINGS = ModelSettings(
    default_model=MODEL_A,
    allowed=(MODEL_A, MODEL_B),
    providers_with_key=frozenset({"anthropic", "openai"}),
)


@dataclass(frozen=True)
class Info:
    """Shaped like ``registry.ComponentInfo``: what the prompt builder reads."""

    name: str
    signature: str
    description: str
    category: str


_CHILD_NAMES = [
    "Column",
    "Row",
    "Text",
    "ProgressBar",
    "Checklist",
    "GoldBalance",
    "BagCapacity",
    "ItemTracker",
]


def _prop(name: str, required: bool, schema: dict[str, object]) -> dict[str, object]:
    return {"name": name, "required": required, "schema": schema}


def _children(max_items: int) -> dict[str, object]:
    return _prop(
        "children",
        True,
        {
            "kind": "array",
            "maxItems": max_items,
            "items": {"kind": "component", "names": list(_CHILD_NAMES)},
        },
    )


def _text(max_length: int) -> dict[str, object]:
    return {"kind": "string", "maxLength": max_length}


def _num(low: int, high: int, *, integer: bool = False) -> dict[str, object]:
    schema: dict[str, object] = {"kind": "number", "minimum": low, "maximum": high}
    if integer:
        schema["integer"] = True
    return schema


_COLOR: dict[str, object] = {"kind": "string", "format": "color", "maxLength": 16}

# The nine P0 components as a normalized library (docs/contracts.md section 3), frozen here
# so that wording changes in library/library-spec.json do not move these tests.
_COMPONENTS: list[tuple[Info, list[dict[str, object]]]] = [
    (
        Info(
            "Panel",
            "Panel(title: string, children: any[], width?: number)",
            "The movable window. Exactly one per program, as the root statement.",
            "layout",
        ),
        [_prop("title", True, _text(80)), _children(32), _prop("width", False, _num(160, 600))],
    ),
    (
        Info("Column", "Column(children: any[], gap?: number)", "Stacks children.", "layout"),
        [_children(32), _prop("gap", False, _num(0, 32))],
    ),
    (
        Info("Row", "Row(children: any[], gap?: number)", "Children side by side.", "layout"),
        [_children(6), _prop("gap", False, _num(0, 32))],
    ),
    (
        Info(
            "Text",
            "Text(content: string, size?: number, color?: string)",
            "A line or paragraph of text.",
            "display",
        ),
        [
            _prop("content", True, _text(400)),
            _prop("size", False, _num(8, 32)),
            _prop("color", False, _COLOR),
        ],
    ),
    (
        Info(
            "ProgressBar",
            "ProgressBar(label: string, value: number, maximum: number, color?: string)",
            "A labelled bar for a fixed amount.",
            "display",
        ),
        [
            _prop("label", True, _text(80)),
            _prop("value", True, _num(0, 1000000000)),
            _prop("maximum", True, _num(1, 1000000000)),
            _prop("color", False, _COLOR),
        ],
    ),
    (
        Info(
            "Checklist",
            "Checklist(title: string, items: string[])",
            "A titled list of tick boxes.",
            "interactive",
        ),
        [
            _prop("title", True, _text(80)),
            _prop(
                "items",
                True,
                {"kind": "array", "minItems": 1, "maxItems": 20, "items": _text(80)},
            ),
        ],
    ),
    (
        Info("GoldBalance", "GoldBalance(label?: string)", "The character's money.", "game"),
        [_prop("label", False, _text(40))],
    ),
    (
        Info("BagCapacity", "BagCapacity(label?: string)", "Occupied bag slots.", "game"),
        [_prop("label", False, _text(40))],
    ),
    (
        Info(
            "ItemTracker",
            "ItemTracker(itemId: number, goal: number)",
            "How many of one item the character carries.",
            "game",
        ),
        [
            _prop("itemId", True, _num(1, 9999999, integer=True)),
            _prop("goal", True, _num(1, 100000, integer=True)),
        ],
    ),
]

INFOS: list[Info] = [info for info, _ in _COMPONENTS]
NORMALIZED: dict[str, object] = {
    "id": "framecraft",
    "version": "9.9.9",
    "root": "Panel",
    "componentOrder": [info.name for info in INFOS],
    "components": {
        info.name: {
            "name": info.name,
            "description": info.description,
            "category": info.category,
            "props": props,
        }
        for info, props in _COMPONENTS
    },
    "functions": {},
    "actions": {},
}
GROUPS: tuple[ComponentGroup, ...] = (
    ComponentGroup("Layout", ("Panel", "Column", "Row")),
    ComponentGroup("Display", ("Text", "ProgressBar")),
    ComponentGroup("Interactive", ("Checklist",)),
    ComponentGroup("Live game data", ("GoldBalance", "BagCapacity", "ItemTracker")),
)
LIBRARY: PromptLibrary = build_library(INFOS, NORMALIZED, GROUPS)


@dataclass
class Gate:
    """A script step that blocks the fake model until the test opens it."""

    event: asyncio.Event = field(default_factory=asyncio.Event)

    def open(self) -> None:
        self.event.set()


type Step = AIMessageChunk | BaseException | Gate
type Script = Sequence[Step]


def text(value: str) -> AIMessageChunk:
    """A plain string chunk, as Chat Completions style providers stream."""
    return AIMessageChunk(content=value)


def blocks(*items: str | Mapping[str, object]) -> AIMessageChunk:
    """A content-block chunk, as Anthropic and the OpenAI Responses API stream."""
    content: list[str | dict[Any, Any]] = [
        item if isinstance(item, str) else dict(item) for item in items
    ]
    return AIMessageChunk(content=content)


class FakeChatModel:
    """Plays one script per ``astream`` call and records how each call ended."""

    def __init__(self, *scripts: Script) -> None:
        self._scripts = list(scripts)
        self.calls: list[list[BaseMessage]] = []
        self.configs: list[RunnableConfig | None] = []
        self.started = 0
        self.finished = 0
        self.cancelled = 0
        self.exhausted = 0

    def astream(
        self, input: Sequence[BaseMessage], config: RunnableConfig | None = None
    ) -> AsyncIterator[AIMessageChunk]:
        self.calls.append(list(input))
        self.configs.append(config)
        index = len(self.calls) - 1
        script = self._scripts[min(index, len(self._scripts) - 1)]
        return self._play(script)

    async def _play(self, script: Script) -> AsyncIterator[AIMessageChunk]:
        self.started += 1
        try:
            for step in script:
                if isinstance(step, Gate):
                    await step.event.wait()
                elif isinstance(step, BaseException):
                    raise step
                else:
                    yield step
            self.exhausted += 1
        except asyncio.CancelledError:
            self.cancelled += 1
            raise
        finally:
            self.finished += 1


class FakeFactory:
    """A ``ChatModelFactory`` that hands out one fake model and records its arguments."""

    def __init__(self, model: ChatModel) -> None:
        self.model = model
        self.requests: list[tuple[str, int, float]] = []

    def __call__(self, model_id: str, *, max_tokens: int, timeout: float) -> ChatModel:
        self.requests.append((model_id, max_tokens, timeout))
        return self.model


class ScriptedLangChainModel(BaseChatModel):
    """A real ``BaseChatModel`` whose stream is a fixed list of chunks.

    It runs LangChain's own ``astream`` plumbing, so the tests see chunks exactly as a
    provider integration would deliver them.
    """

    chunks: list[AIMessageChunk]

    def _generate(
        self,
        messages: list[BaseMessage],
        stop: list[str] | None = None,
        run_manager: CallbackManagerForLLMRun | None = None,
        **kwargs: Any,
    ) -> ChatResult:
        raise NotImplementedError

    async def _astream(
        self,
        messages: list[BaseMessage],
        stop: list[str] | None = None,
        run_manager: AsyncCallbackManagerForLLMRun | None = None,
        **kwargs: Any,
    ) -> AsyncIterator[ChatGenerationChunk]:
        for chunk in self.chunks:
            yield ChatGenerationChunk(message=chunk)

    @property
    def _llm_type(self) -> str:
        return "scripted"


class ToolCallingFake(BaseChatModel):
    """A real ``BaseChatModel`` for agents: scripted replies, and ``bind_tools`` is recorded.

    Reply ``n`` answers model call ``n``; the last reply repeats. ``delay`` makes every call
    slow, for the time-limit test.
    """

    replies: list[AIMessage]
    delay: float = 0.0
    seen: list[list[BaseMessage]] = Field(default_factory=list[list[BaseMessage]])
    bound_tools: list[str] = Field(default_factory=list[str])

    def _reply(self, messages: list[BaseMessage]) -> ChatResult:
        self.seen.append(list(messages))
        reply = self.replies[min(len(self.seen), len(self.replies)) - 1]
        return ChatResult(generations=[ChatGeneration(message=reply)])

    def _generate(
        self,
        messages: list[BaseMessage],
        stop: list[str] | None = None,
        run_manager: CallbackManagerForLLMRun | None = None,
        **kwargs: Any,
    ) -> ChatResult:
        return self._reply(messages)

    async def _agenerate(
        self,
        messages: list[BaseMessage],
        stop: list[str] | None = None,
        run_manager: AsyncCallbackManagerForLLMRun | None = None,
        **kwargs: Any,
    ) -> ChatResult:
        if self.delay:
            await asyncio.sleep(self.delay)
        return self._reply(messages)

    def bind_tools(
        self,
        tools: Sequence[dict[str, Any] | type | Callable[..., Any] | BaseTool],
        *,
        tool_choice: str | None = None,
        **kwargs: Any,
    ) -> Runnable[LanguageModelInput, AIMessage]:
        self.bound_tools = [tool.name for tool in tools if isinstance(tool, BaseTool)]
        return self

    @property
    def _llm_type(self) -> str:
        return "tool-calling-fake"


def tool_call(tool: str, call_id: str, /, **args: object) -> AIMessage:
    """An assistant turn that only asks for one tool call."""
    return AIMessage(
        content="",
        tool_calls=[ToolCall(name=tool, args=dict(args), id=call_id, type="tool_call")],
    )


async def no_sleep(_: float) -> None:
    """Retry backoff that does not wait."""


def make_service(
    model: ChatModel,
    *,
    settings: ModelSettings = SETTINGS,
    limits: GenerationLimits | None = None,
    clock: Callable[[], float] | None = None,
) -> tuple[GenerationService, FakeFactory]:
    factory = FakeFactory(model)
    if clock is None:
        service = GenerationService(
            settings, model_factory=factory, library=LIBRARY, limits=limits, sleep=no_sleep
        )
    else:
        service = GenerationService(
            settings,
            model_factory=factory,
            library=LIBRARY,
            limits=limits,
            sleep=no_sleep,
            clock=clock,
        )
    return service, factory


async def collect(events: AsyncIterator[StreamEvent]) -> list[StreamEvent]:
    return [event async for event in events]


async def wait_until(condition: Callable[[], bool], turns: int = 200) -> None:
    """Let the event loop run until ``condition`` holds."""
    for _ in range(turns):
        if condition():
            return
        await asyncio.sleep(0)
    raise AssertionError("condition was not reached")
