"""The query catalog (``tools`` in ``library/library-spec.json``) against its two runners.

Every query the model can call must exist in the game (``addon/FrameCraft/queries.lua``) and in
Studio's mock character, and both must return what the catalog promises: every required field,
with the declared type. Values are checked against the stubbed client (``wow_stubs.lua``) and
the Studio fixture, so a renamed field or a forgotten query fails here, not in a player's panel.
"""

from __future__ import annotations

import json
from collections.abc import Mapping
from typing import Any, cast

import pytest

from framecraft import config
from framecraft.luart import LuaHost

REPO = config.REPO_ROOT
STUBS = REPO / "tests" / "lua" / "addon" / "wow_stubs.lua"

# Arguments (as Lua) that make each query return rows; queries not listed take {}.
SAMPLE_ARGS: dict[str, str] = {
    "items": "{ itemIds = { 3858, 7912 } }",
    "cooldowns": '{ spells = { "Hammer of Justice", "Lay on Hands" } }',
    "friends": '{ list = "guild" }',
    "auras": '{ unit = "player", kind = "helpful" }',
}


def _catalog() -> list[dict[str, Any]]:
    spec = json.loads(config.LIBRARY_SPEC_PATH.read_text(encoding="utf-8"))
    return cast(list[dict[str, Any]], spec["tools"])


def _files(list_file: str) -> list[str]:
    lines = (REPO / list_file).read_text(encoding="utf-8").splitlines()
    return [line.strip() for line in lines if line.strip() and not line.startswith("#")]


def _to_python(value: Any) -> Any:
    """A Lua table (through lupa) as dicts and lists; 1..n keys become a list."""
    if value is None or isinstance(value, (bool, int, float, str)):
        return value
    items = dict(value.items())
    if not items:
        return []
    if all(isinstance(k, int) for k in items) and sorted(items) == list(range(1, len(items) + 1)):
        return [_to_python(items[i]) for i in range(1, len(items) + 1)]
    return {str(k): _to_python(v) for k, v in items.items()}


def _check(value: Any, schema: Mapping[str, Any], path: str, problems: list[str]) -> None:
    kind: object = schema.get("type")
    kinds: list[object] = cast(list[object], kind) if isinstance(kind, list) else [kind]
    if value is None:
        if "null" not in kinds:
            problems.append(f"{path}: null")
        return
    if "object" in kinds:
        if value == []:
            value = {}
        if not isinstance(value, dict):
            problems.append(f"{path}: not an object")
            return
        fields = cast(dict[str, Any], value)
        props = cast(Mapping[str, Any], schema.get("properties", {}))
        for name in cast(list[str], schema.get("required", [])):
            sub_type = cast(Mapping[str, Any], props.get(name, {})).get("type")
            nullable = isinstance(sub_type, list) and "null" in sub_type
            # Lua has no null in a table: a nullable field reads as null when it is absent.
            if name not in fields and not nullable:
                problems.append(f"{path}.{name}: missing")
        for name, sub in props.items():
            if name in fields:
                _check(fields[name], sub, f"{path}.{name}", problems)
        for name in fields:
            if name not in props:
                problems.append(f"{path}.{name}: not in the catalog")
    elif "array" in kinds:
        if value == {}:
            value = []
        if not isinstance(value, list):
            problems.append(f"{path}: not a list")
            return
        for i, item in enumerate(cast(list[Any], value)):
            _check(item, schema.get("items", {}), f"{path}[{i}]", problems)
    elif "number" in kinds or "integer" in kinds:
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            problems.append(f"{path}: not a number ({value!r})")
    elif "string" in kinds:
        if not isinstance(value, str):
            problems.append(f"{path}: not text ({value!r})")
    elif "boolean" in kinds and not isinstance(value, bool):
        problems.append(f"{path}: not true or false ({value!r})")


def _lua_args(host: LuaHost, tool: str) -> Any:
    return host.function(f"function() return {SAMPLE_ARGS.get(tool, '{}')} end")()


def _game_host() -> LuaHost:
    host = LuaHost("5.4", groups=("openui", "library", "framecraft"))
    host.load_file(STUBS)
    for rel in _files("addon/FrameCraft/files.txt"):
        host.load_file(REPO / "addon" / "FrameCraft" / rel)
    return host


def _studio_host() -> LuaHost:
    host = LuaHost("5.4", groups=("openui", "library", "framecraft"))
    for rel in _files("studio/lua/files.txt"):
        host.load_file(REPO / "studio" / "lua" / rel)
    return host


TOOLS = _catalog()


@pytest.mark.parametrize("tool", TOOLS, ids=[t["name"] for t in TOOLS])
def test_the_game_answers_every_catalog_query_in_its_shape(tool: dict[str, Any]) -> None:
    host = _game_host()
    run = host.function(
        """function(ns, tool, args)
            local data = ns.FrameCraft.Addon.NativeData.new({
                onError = function(_, err) error(err) end })
            return ns.FrameCraft.Addon.Queries[tool] ~= nil, data:query(tool, args)
        end"""
    )
    exists, result = run(host.ns, tool["name"], _lua_args(host, tool["name"]))
    assert exists, f"no fetcher for {tool['name']} in queries.lua"
    assert result is not None, f"{tool['name']} returned nothing against the stubs"
    problems: list[str] = []
    _check(_to_python(result), tool["outputSchema"], tool["name"], problems)
    assert problems == []


@pytest.mark.parametrize("tool", TOOLS, ids=[t["name"] for t in TOOLS])
def test_studio_mock_answers_every_catalog_query_in_its_shape(tool: dict[str, Any]) -> None:
    host = _studio_host()
    run = host.function(
        """function(ns, tool, args)
            local data = ns.Studio.MockData.new(ns.Studio.MockCharacter)
            return data:query(tool, args)
        end"""
    )
    result = run(host.ns, tool["name"], _lua_args(host, tool["name"]))
    assert result is not None, f"the Studio mock has no data for {tool['name']}"
    value = _to_python(result)
    problems: list[str] = []
    _check(value, tool["outputSchema"], tool["name"], problems)
    assert problems == []
    rows: object = cast(dict[str, Any], value).get("rows") if isinstance(value, dict) else None
    if isinstance(rows, list):
        assert rows, f"the Studio mock for {tool['name']} has no rows to show"
