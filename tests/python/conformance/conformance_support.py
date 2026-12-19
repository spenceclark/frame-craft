"""Adapter between the upstream OpenUI fixtures and the Lua runtime.

Follows vendor/openui-spec/fixtures/1.0/README.md ("Testing your implementation"): load
``library.json``, parse ``input.oui`` (or push ``chunks.json`` and end the stream), summarize the
result and compare it with ``expected.json`` using the comparison rules of that README.
"""

from __future__ import annotations

import json
from collections import Counter
from dataclasses import dataclass
from functools import cache
from pathlib import Path
from typing import Any, Final, cast

from framecraft import config, registry
from framecraft.luart import LUA_VERSIONS, Json, LuaHost, LuaVersion

FIXTURES_DIR: Final = config.UPSTREAM_FIXTURES_DIR
AREAS: Final = (
    "grammar",
    "entry",
    "streaming",
    "evaluation",
    "state",
    "actions",
    "editing",
    "errors",
)
VERSIONS: Final[tuple[LuaVersion, ...]] = LUA_VERSIONS

# The fixture library declares @Upper without an implementation; a runner supplies it.
_OPTIONS_LUA: Final = """function(library)
    return {
        library = library,
        functions = {
            Upper = function(args) return string.upper(args.text) end,
        },
    }
end"""

# Lua-side helpers for converting results: identity and shape are decided inside Lua.
_INSPECT_LUA: Final = """function(OpenUI)
    local null, isArray = OpenUI.null, OpenUI.isArray
    return {
        isNull = function(v) return rawequal(v, null) end,
        isArray = function(v) return isArray(v) or #v > 0 end,
        length = function(v) return #v end,
        listKeys = function(v)
            local out, n = {}, 0
            for k in pairs(v) do n = n + 1; out[n] = k end
            return out, n
        end,
    }
end"""


# Level 2 (README "Action and form cases"): mounts the program with OpenUI.mount and replays
# interactions.json through test renderers for Form, Input and Button, like the reference runner
# (packages/react-lang/src/__tests__/conformance.interactions.test.tsx). Only the test renderers
# live here; running plans, tools, form state and events is the runtime's job
# (lua/openui/interact.lua).
_INTERACT_LUA: Final = """function(OpenUI, options, source, steps)
    local array, isBinding = OpenUI.array, OpenUI.isBinding
    local events, calls, problems = array(), array(), array()
    local tools = {}
    local function setTool(name, result)
        tools[name] = function(args)
            calls[#calls + 1] = { tool = name, args = args }
            return result
        end
    end
    -- Tool steps before the first user step apply before the program mounts.
    local i = 1
    while steps[i] and steps[i].tool ~= nil do
        setTool(steps[i].tool, steps[i].result)
        i = i + 1
    end
    local session = OpenUI.new({ library = options.library, functions = options.functions })
    local ui = OpenUI.mount(session, {
        tools = tools,
        forms = { Form = "name" },
        onEvent = function(event) events[#events + 1] = event end,
    })
    session:append(source)
    session:finish()
    ui:start()
    local summary = OpenUI.summarize(session:getResult())
    while steps[i] do
        local s = steps[i]
        if s.tool ~= nil then
            setTool(s.tool, s.result)
        else
            local id, text, kind = s.click, nil, "Button"
            if s.type ~= nil then id, text, kind = s.type[1], s.type[2], "Input" end
            local node, formName = ui:find(id)
            if not node or node.type ~= kind then
                problems[#problems + 1] = "step " .. i .. ": nothing rendered for " .. tostring(id)
                break
            end
            if kind == "Input" then
                -- A bound $variable takes the plain value; a form field records its componentType.
                local value = node.props.value
                if isBinding(value) then
                    ui:setState(value["$binding"], text)
                else
                    ui:setField(formName, "input", node.props.name, text)
                end
            else
                ui:run(node, "action", formName)
            end
        end
        i = i + 1
    end
    local state = session:getResult().state
    return { events = events, calls = calls, problems = problems, state = state, summary = summary }
end"""


@dataclass(frozen=True)
class Case:
    """One fixture folder."""

    area: str
    name: str
    path: Path

    @property
    def id(self) -> str:
        return f"{self.area}/{self.name}"

    @property
    def kind(self) -> str:
        if (self.path / "validation.json").is_file():
            return "validation"
        if (self.path / "patch.oui").is_file():
            return "editing"
        if (self.path / "chunks.json").is_file():
            return "streaming"
        return "program"

    @property
    def has_interactions(self) -> bool:
        return (self.path / "interactions.json").is_file()

    @property
    def is_roundtrip(self) -> bool:
        return "-roundtrip-" in self.name

    def text(self, name: str) -> str:
        """A fixture file as text.

        Upstream stores the fixtures with LF line endings. A Windows checkout with
        ``core.autocrlf`` rewrites them to CRLF, which would change the value of a multi-line
        string literal, so line endings are normalized back to LF here.
        """
        return (self.path / name).read_bytes().decode("utf-8").replace("\r\n", "\n")

    def json(self, name: str) -> Any:
        return json.loads(self.text(name))


def discover() -> list[Case]:
    """Every case folder of every area, in a stable order. Nothing is filtered here."""
    cases: list[Case] = []
    for area in AREAS:
        area_dir = FIXTURES_DIR / area
        for folder in sorted(p for p in area_dir.iterdir() if p.is_dir()):
            cases.append(Case(area, folder.name, folder))
    return cases


class Runtime:
    """One Lua state with the OpenUI runtime and the fixture library loaded."""

    def __init__(self, version: LuaVersion) -> None:
        self.version = version
        self.host = LuaHost(version, groups=("openui",))
        spec = registry.load_spec(FIXTURES_DIR / "library.json")
        self.library: Any = self.host.to_lua(registry.normalize(spec))
        self._options: Any = self.host.function(_OPTIONS_LUA, "conformance-options")
        self._interact: Any = self.host.function(_INTERACT_LUA, "conformance-interact")
        inspect: Any = self.host.function(_INSPECT_LUA, "conformance-inspect")
        self._inspect: Any = inspect(self.host.ns["OpenUI"])

    def options(self) -> Any:
        return self._options(self.library)

    def to_json(self, value: Any, depth: int = 0) -> Json:
        """Lua data to JSON-like Python data; ``OpenUI.null`` becomes ``None``.

        ``LuaHost.to_python`` compares the lupa proxy of a value with the proxy of
        ``OpenUI.null`` using ``==``. Two proxies of one Lua table are not equal in lupa 2.9, so
        it returns ``{}`` for null. The identity check therefore runs inside Lua here.
        """
        if depth > 200:
            raise AssertionError("Lua value is nested too deeply")
        if value is None or isinstance(value, bool | str | int):
            return value
        if isinstance(value, bytes):
            return value.decode("utf-8", errors="replace")
        if isinstance(value, float):
            return int(value) if value.is_integer() and abs(value) < 2**53 else value
        inspect = self._inspect
        if inspect.isNull(value):
            return None
        if inspect.isArray(value):
            return [
                self.to_json(value[i], depth + 1) for i in range(1, int(inspect.length(value)) + 1)
            ]
        out: dict[str, Json] = {}
        keys, count = inspect.listKeys(value)
        for i in range(1, int(count) + 1):
            key: Any = keys[i]
            if isinstance(key, float) and key.is_integer():
                key = int(key)
            out[str(key)] = self.to_json(value[keys[i]], depth + 1)
        return out

    def _summary(self, result: Any) -> dict[str, Json]:
        summary = self.to_json(self.host.call("OpenUI.summarize", result))
        assert isinstance(summary, dict)
        return summary

    def _errors(self, result: Any) -> list[dict[str, Json]]:
        errors = self.to_json(result["errors"])
        if isinstance(errors, dict) and not errors:
            return []
        assert isinstance(errors, list)
        return [cast(dict[str, Json], item) for item in errors]

    def parse(self, source: str | bytes) -> Any:
        """Batch parse; returns the raw Lua result table."""
        return self.host.call("OpenUI.parse", source, self.library, self.options())

    def stream(self, chunks: list[str] | list[bytes]) -> Any:
        """Push the chunks one by one, end the stream; returns the raw Lua result table."""
        session = self.host.call("OpenUI.new", self.options())
        for chunk in chunks:
            self.host.method(session, "append", chunk)
        self.host.method(session, "finish")
        return self.host.method(session, "getResult")

    def summarize(self, result: Any) -> dict[str, Json]:
        return self._summary(result)

    def error_objects(self, result: Any) -> list[dict[str, Json]]:
        return self._errors(result)

    def merge(self, current: str, patch: str) -> str:
        merged = self.host.call("OpenUI.merge", current, patch)
        assert isinstance(merged, str)
        return merged

    def serialize(self, result: Any) -> str:
        text = self.host.call("OpenUI.serialize", result, self.library)
        assert isinstance(text, str)
        return text

    def interact(self, source: str, steps: list[Json]) -> dict[str, Json]:
        """Level 2: mount ``source``, replay the interactions, return events, calls and state."""
        out = self.to_json(
            self._interact(self.host.ns["OpenUI"], self.options(), source, self.host.to_lua(steps))
        )
        assert isinstance(out, dict)
        return out

    def validate_rules(self, rules: Json, value: Json) -> bool:
        # Returns (valid, failedRule); lupa hands back a tuple for two return values.
        outcome: Any = self.host.call(
            "OpenUI.validateRules", self.host.to_lua(rules), self.host.to_lua(value)
        )
        if isinstance(outcome, tuple):
            return cast(tuple[Any, ...], outcome)[0] is True
        return outcome is True


@cache
def runtime(version: LuaVersion) -> Runtime:
    return Runtime(version)


def _error_key(entry: dict[str, Json]) -> tuple[str, str | None]:
    statement = entry.get("statementId")
    return str(entry.get("code")), statement if isinstance(statement, str) else None


def _compare_errors(actual: list[dict[str, Json]], expected: list[dict[str, Json]]) -> str | None:
    """Multiset comparison; an expected entry without statementId matches any statement."""
    remaining = Counter(_error_key(entry) for entry in actual)
    wildcards: list[str] = []
    missing: list[str] = []
    for entry in expected:
        code, statement = _error_key(entry)
        if statement is None:
            wildcards.append(code)
        elif remaining[(code, statement)] > 0:
            remaining[(code, statement)] -= 1
        else:
            missing.append(f"{code}@{statement}")
    for code in wildcards:
        match = next(
            (key for key, count in remaining.items() if count > 0 and key[0] == code), None
        )
        if match is None:
            missing.append(f"{code}@*")
        else:
            remaining[match] -= 1
    extra = [f"{code}@{statement}" for (code, statement), count in remaining.items() if count > 0]
    if missing or extra:
        return f"errors differ: missing {missing}, unexpected {extra}"
    return None


def _as_list(value: Json) -> list[Json]:
    if isinstance(value, list):
        return value
    if isinstance(value, dict) and not value:
        return []
    raise AssertionError(f"expected a list, got {value!r}")


def compare(actual: dict[str, Json], expected: dict[str, Json]) -> list[str]:
    """Differences between a canonical summary and ``expected.json`` (empty when they match)."""
    problems: list[str] = []
    if actual.get("root") != expected.get("root"):
        problems.append(
            "root differs:\n  expected "
            + json.dumps(expected.get("root"), ensure_ascii=False, sort_keys=True)
            + "\n  actual   "
            + json.dumps(actual.get("root"), ensure_ascii=False, sort_keys=True)
        )
    error_problem = _compare_errors(
        [cast(dict[str, Json], e) for e in _as_list(actual.get("errors"))],
        [cast(dict[str, Json], e) for e in _as_list(expected.get("errors", []))],
    )
    if error_problem:
        problems.append(error_problem)
    for key in ("unresolved", "orphans"):
        got = {str(item) for item in _as_list(actual.get(key))}
        want = {str(item) for item in _as_list(expected.get(key, []))}
        if got != want:
            problems.append(f"{key} differs: expected {sorted(want)}, actual {sorted(got)}")
    if bool(actual.get("incomplete")) != bool(expected.get("incomplete", False)):
        problems.append(f"incomplete differs: actual {actual.get('incomplete')!r}")
    if "state" in expected and actual.get("state") != expected["state"]:
        problems.append(
            f"state differs: expected {expected['state']!r}, actual {actual.get('state')!r}"
        )
    if "statements" in expected and _as_list(actual.get("statements")) != expected["statements"]:
        problems.append(
            f"statements differ: expected {expected['statements']!r}, "
            f"actual {actual.get('statements')!r}"
        )
    return problems


def _canonical(value: object) -> str:
    """JSON text for a deep comparison; dict key order does not matter."""
    return json.dumps(value, sort_keys=True, ensure_ascii=False)


def compare_interactions(actual: dict[str, Json], expected: dict[str, Json]) -> list[str]:
    """``interactions.json`` ``expected`` against what the runtime did (fixtures README).

    Same rules as the reference runner: each expected event is compared on the keys it lists
    (``null`` means absent or null), state key by key, and tool calls in order with consecutive
    identical calls counted once.
    """
    problems = [str(p) for p in _as_list(actual.get("problems"))]
    events = [cast(dict[str, Json], e) for e in _as_list(actual.get("events"))]
    want_events = [cast(dict[str, Json], e) for e in _as_list(expected.get("events", []))]
    events_ok = len(events) == len(want_events) and all(
        _canonical(got.get(key)) == _canonical(value)
        for want, got in zip(want_events, events, strict=True)
        for key, value in want.items()
    )
    if not events_ok:
        problems.append(f"events: expected {_canonical(want_events)}, got {_canonical(events)}")
    state = actual.get("state")
    state = state if isinstance(state, dict) else {}
    want_state = expected.get("state", {})
    assert isinstance(want_state, dict)
    for key, value in want_state.items():
        if _canonical(state.get(key)) != _canonical(value):
            problems.append(f"state {key}: expected {value!r}, got {state.get(key)!r}")
    if "toolCalls" in expected:
        calls: list[Json] = []
        for call in _as_list(actual.get("calls")):
            if not calls or _canonical(calls[-1]) != _canonical(call):
                calls.append(call)
        if _canonical(calls) != _canonical(expected["toolCalls"]):
            problems.append(
                f"toolCalls: expected {_canonical(expected['toolCalls'])}, got {_canonical(calls)}"
            )
    return problems


def compare_error_objects(
    actual: list[dict[str, Json]], expected: list[dict[str, Json]]
) -> list[str]:
    """``errorObjects``: each expected object must match one error on the keys it lists."""
    problems: list[str] = []
    pool = list(actual)
    for want in expected:
        match = next(
            (got for got in pool if all(got.get(key) == value for key, value in want.items())),
            None,
        )
        if match is None:
            problems.append(f"no error object matches {want!r}; actual {actual!r}")
        else:
            pool.remove(match)
    return problems
