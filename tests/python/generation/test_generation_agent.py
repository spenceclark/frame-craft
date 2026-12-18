"""The opt-in design assistant: registry tools, bounds, and a clean OpenUI stream."""

from __future__ import annotations

from pathlib import Path

import httpx
import pytest
from generation_fakes import (
    LIBRARY,
    MODEL_A,
    SETTINGS,
    FakeChatModel,
    FakeFactory,
    ToolCallingFake,
    collect,
    no_sleep,
    text,
    tool_call,
)
from langchain_core.language_models import BaseChatModel
from langchain_core.messages import AIMessage, HumanMessage, SystemMessage, ToolMessage

from framecraft import config
from framecraft.agent import (
    ASSISTANT_PROMPT,
    AssistantLimits,
    DesignAssistant,
    build_tools,
    describe_component,
    summarize_components,
)
from framecraft.api import CSRF_HEADER, create_app
from framecraft.generation import GenerationRequest, GenerationService
from framecraft.stream import DeltaEvent, DoneEvent, StartEvent

EXAMPLES = {"ItemTracker": "ore = ItemTracker(3858, 50)"}
REQUEST = GenerationRequest("Track 50 copper ore, item 2770", use_assistant=True)
BRIEF = "Panel titled Mining. One ItemTracker for item 2770 with goal 50."
PLAN: list[AIMessage] = [
    tool_call("list_components", "call-1", category="game"),
    tool_call("get_component_details", "call-2", name="ItemTracker"),
    AIMessage(content=BRIEF),
]


class AgentModels:
    """An ``AgentModelFactory`` that hands out one fake and records what was asked."""

    def __init__(self, model: BaseChatModel) -> None:
        self.model = model
        self.requests: list[tuple[str, int, float]] = []

    def __call__(self, model_id: str, *, max_tokens: int, timeout: float) -> BaseChatModel:
        self.requests.append((model_id, max_tokens, timeout))
        return self.model


def assistant_with(
    model: BaseChatModel, limits: AssistantLimits | None = None
) -> tuple[DesignAssistant, AgentModels]:
    models = AgentModels(model)
    assistant = DesignAssistant(LIBRARY, examples=EXAMPLES, model_factory=models, limits=limits)
    return assistant, models


# -- the tools -------------------------------------------------------------------------------


def test_list_components_filters_by_category() -> None:
    game = summarize_components(LIBRARY, "game").splitlines()
    assert game == [
        "GoldBalance [game]: The character's money.",
        "BagCapacity [game]: Occupied bag slots.",
        "ItemTracker [game]: How many of one item the character carries.",
    ]
    assert len(summarize_components(LIBRARY, "all").splitlines()) == 9
    assert summarize_components(LIBRARY, " Layout ").splitlines()[0].startswith("Panel [layout]")
    assert summarize_components(LIBRARY, "") == summarize_components(LIBRARY, "all")
    unknown = summarize_components(LIBRARY, "combat")
    assert (
        unknown == "Unknown category 'combat'. Use one of: all, display, game, interactive, layout."
    )


def test_get_component_details_gives_signature_limits_example_and_constraints() -> None:
    assert describe_component(LIBRARY, EXAMPLES, "ItemTracker").splitlines() == [
        "Signature: ItemTracker(itemId: number, goal: number)",
        "What it does: How many of one item the character carries.",
        "Arguments, in order:",
        "- itemId (required): whole number, 1 to 9999999",
        "- goal (required): whole number, 1 to 100000",
        "Example: ore = ItemTracker(3858, 50)",
        "Game constraints: Reads live game data on its own and updates in place. It is "
        "display only: it cannot be given a computed value and it never acts for the player.",
    ]
    panel = describe_component(LIBRARY, EXAMPLES, " Panel ")
    assert "This is the root" in panel and "Example:" not in panel
    assert "ticks are saved" in describe_component(LIBRARY, EXAMPLES, "Checklist")
    unknown = describe_component(LIBRARY, EXAMPLES, "CastSpell")
    assert unknown.startswith("Unknown component 'CastSpell'. Components: Panel, Column")


def test_the_agent_has_exactly_two_read_only_tools() -> None:
    tools = build_tools(LIBRARY, EXAMPLES)
    assert [tool.name for tool in tools] == ["list_components", "get_component_details"]
    assert tools[0].invoke({"category": "interactive"}) == (
        "Checklist [interactive]: A titled list of tick boxes."
    )
    assert tools[0].invoke({}) == summarize_components(LIBRARY, "all")
    assert tools[1].invoke({"name": "Row"}) == describe_component(LIBRARY, EXAMPLES, "Row")
    for word in ("@", "$", "Query(", "Mutation("):
        assert word not in ASSISTANT_PROMPT


def test_assistant_from_the_real_registry() -> None:
    if not config.LIBRARY_SPEC_PATH.is_file():
        pytest.skip("library/library-spec.json is not there yet")
    assistant = DesignAssistant.from_registry(
        model_factory=AgentModels(ToolCallingFake(replies=PLAN))
    )
    listing = assistant.tools[0].invoke({"category": "all"})
    details = assistant.tools[1].invoke({"name": "Panel"})
    assert isinstance(listing, str) and "Panel [layout]" in listing
    assert isinstance(details, str) and "Signature: Panel(title: string" in details
    data = assistant.tools[0].invoke({"category": "data"})
    assert isinstance(data, str) and data.splitlines()[0].startswith("player [data]: ")
    assert "GoldBalance" not in listing and "professions [data]" in listing
    professions = assistant.tools[1].invoke({"name": "professions"})
    assert isinstance(professions, str)
    assert professions.startswith("Live game data source professions: ")
    assert "Result fields: {rows: [{" in professions and "level: number" in professions
    items = assistant.tools[1].invoke({"name": "items"})
    assert isinstance(items, str) and "itemIds" in items


# -- the agent run ---------------------------------------------------------------------------


async def test_agent_uses_the_tools_and_returns_the_brief() -> None:
    model = ToolCallingFake(replies=PLAN)
    assistant, models = assistant_with(model)

    brief = await assistant(REQUEST, MODEL_A)

    assert brief == BRIEF
    assert models.requests == [(MODEL_A, 700, 20.0)]
    assert model.bound_tools == ["list_components", "get_component_details"]
    assert len(model.seen) == 3
    first, last = model.seen[0], model.seen[-1]
    assert isinstance(first[0], SystemMessage) and first[0].content == ASSISTANT_PROMPT
    assert isinstance(first[1], HumanMessage)
    assert first[1].content == (
        "<request>\nTrack 50 copper ore, item 2770\n</request>\n\n"
        "Write the design brief for this panel."
    )
    results = [message.content for message in last if isinstance(message, ToolMessage)]
    assert results == [
        summarize_components(LIBRARY, "game"),
        describe_component(LIBRARY, EXAMPLES, "ItemTracker"),
    ]


async def test_an_edit_gives_the_agent_the_current_definition_as_data() -> None:
    model = ToolCallingFake(replies=[AIMessage(content=BRIEF)])
    assistant, _ = assistant_with(model)
    await assistant(GenerationRequest("Add bags", 'root = Panel("Old", [])'), MODEL_A)
    user = model.seen[0][1].content
    assert isinstance(user, str)
    assert user.startswith('<current_definition>\nroot = Panel("Old", [])\n</current_definition>')


async def test_brief_is_clipped_and_block_content_is_reduced_to_text() -> None:
    long_reply = AIMessage(
        content=[
            {"type": "thinking", "thinking": "hidden plan"},
            {"type": "text", "text": "B" * 5000},
        ]
    )
    assistant, _ = assistant_with(ToolCallingFake(replies=[long_reply]))
    brief = await assistant(REQUEST, MODEL_A)
    assert brief == "B" * 2000


async def test_an_empty_answer_is_no_brief() -> None:
    assistant, _ = assistant_with(ToolCallingFake(replies=[AIMessage(content="   ")]))
    assert await assistant(REQUEST, MODEL_A) is None


async def test_model_and_tool_calls_are_bounded_by_middleware() -> None:
    model = ToolCallingFake(replies=[tool_call("list_components", "loop", category="all")])
    limits = AssistantLimits(max_model_calls=3, max_tool_calls=2)
    assistant, _ = assistant_with(model, limits)

    with pytest.raises(Exception) as caught:
        await assistant(REQUEST, MODEL_A)

    assert type(caught.value).__name__ == "ModelCallLimitExceededError"
    assert len(model.seen) == 3  # never a fourth model call
    tool_results = [m for m in model.seen[-1] if isinstance(m, ToolMessage)]
    real = [m for m in tool_results if m.content == summarize_components(LIBRARY, "all")]
    assert len(real) <= 2  # calls past the tool limit were blocked, not run


async def test_the_agent_run_has_a_time_limit() -> None:
    model = ToolCallingFake(replies=PLAN, delay=5.0)
    assistant, _ = assistant_with(model, AssistantLimits(time_limit_seconds=0.05))
    with pytest.raises(TimeoutError):
        await assistant(REQUEST, MODEL_A)


# -- together with the streamed rendering call -----------------------------------------------


def service_with(assistant: DesignAssistant | None, renderer: FakeChatModel) -> GenerationService:
    return GenerationService(
        SETTINGS,
        model_factory=FakeFactory(renderer),
        library=LIBRARY,
        brief_builder=assistant,
        sleep=no_sleep,
    )


async def test_brief_reaches_the_renderer_and_no_planning_reaches_the_stream() -> None:
    planner = ToolCallingFake(replies=PLAN)
    assistant, _ = assistant_with(planner)
    renderer = FakeChatModel(
        [text('root = Panel("Mining", [ore])\n'), text("ore = ItemTracker(2770, 50)")]
    )
    service = service_with(assistant, renderer)

    events = await collect(service.generate(REQUEST))

    assert [type(event) for event in events] == [StartEvent, DeltaEvent, DeltaEvent, DoneEvent]
    streamed = "".join(event.text for event in events if isinstance(event, DeltaEvent))
    assert streamed == 'root = Panel("Mining", [ore])\nore = ItemTracker(2770, 50)'
    for planning in (BRIEF, "list_components", "get_component_details", "call-1"):
        assert planning not in streamed
    user = renderer.calls[0][1].content
    assert isinstance(user, str)
    assert f"<design_brief>\n{BRIEF}\n</design_brief>" in user
    assert user.endswith("Write the OpenUI Lang program for this panel.")


async def test_assistant_is_off_unless_the_request_opts_in() -> None:
    planner = ToolCallingFake(replies=PLAN)
    assistant, models = assistant_with(planner)
    renderer = FakeChatModel([text("root = Panel()")])
    service = service_with(assistant, renderer)

    await collect(service.generate(GenerationRequest("Track ore")))

    assert models.requests == [] and planner.seen == []
    user = renderer.calls[0][1].content
    assert isinstance(user, str) and "<design_brief>" not in user


async def test_generation_goes_on_without_a_brief_when_the_assistant_fails(
    caplog: pytest.LogCaptureFixture,
) -> None:
    planner = ToolCallingFake(replies=[tool_call("list_components", "loop", category="all")])
    assistant, _ = assistant_with(planner, AssistantLimits(max_model_calls=2))
    renderer = FakeChatModel([text("root = Panel()")])
    service = service_with(assistant, renderer)

    with caplog.at_level("INFO", logger="framecraft.generation"):
        events = await collect(service.generate(REQUEST))

    assert isinstance(events[-1], DoneEvent)
    user = renderer.calls[0][1].content
    assert isinstance(user, str) and "<design_brief>" not in user
    assert "assistant=failed:ModelCallLimitExceededError" in caplog.text


async def test_api_passes_the_assistant_flag(tmp_path: Path) -> None:
    planner = ToolCallingFake(replies=PLAN)
    assistant, _ = assistant_with(planner)
    renderer = FakeChatModel([text("root = Panel()")])
    app = create_app(
        service=service_with(assistant, renderer),
        port=8765,
        studio_dir=tmp_path,
        examples_dir=tmp_path,
        include_deployment=False,
    )
    transport = httpx.ASGITransport(app=app)
    headers = {CSRF_HEADER: str(app.state.csrf_token)}
    async with httpx.AsyncClient(transport=transport, base_url="http://127.0.0.1:8765") as http:
        plain = await http.post("/api/generate", json={"prompt": "x"}, headers=headers)
        assert plain.status_code == 200 and planner.seen == []
        planned = await http.post(
            "/api/generate", json={"prompt": "x", "assistant": True}, headers=headers
        )
    assert planned.status_code == 200 and len(planner.seen) == 3
    assert BRIEF not in planned.text and "list_components" not in planned.text
    assert "event: done" in planned.text
