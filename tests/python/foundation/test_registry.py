"""Registry: LibrarySpec loading, signatures, normalization and the generated Lua table."""

from __future__ import annotations

import importlib.util
from collections.abc import Callable
from pathlib import Path
from typing import Any, cast

import pytest

from framecraft import config, registry
from framecraft.luart import LUA_VERSIONS, LuaHost

FIXTURE_LIBRARY = config.UPSTREAM_FIXTURES_DIR / "library.json"


def _build_registry_module() -> Any:
    path = config.REPO_ROOT / "scripts" / "build_registry.py"
    module_spec = importlib.util.spec_from_file_location("build_registry", path)
    assert module_spec is not None and module_spec.loader is not None
    module = importlib.util.module_from_spec(module_spec)
    module_spec.loader.exec_module(module)
    return module


def test_framecraft_signatures() -> None:
    spec = registry.load_spec()
    signatures = {info.name: info.signature for info in registry.components(spec)}
    assert signatures == {
        "Panel": "Panel(title: string, children: any[], width?: number)",
        "Column": "Column(children: any[], gap?: number)",
        "Row": "Row(children: any[], gap?: number)",
        "Text": "Text(content: string, size?: number, color?: string, icon?: number)",
        "ProgressBar": (
            "ProgressBar(label: string, value: number, maximum: number, color?: string, "
            "icon?: number)"
        ),
        "Timer": "Timer(label: string, timer: string, color?: string, icon?: number)",
        "UnitBar": (
            'UnitBar(label: string, unit: string, kind?: "health" | "power", color?: string, '
            "icon?: number)"
        ),
        "Checklist": "Checklist(title: string, items: string[])",
        "Grid": "Grid(children: any[], columns?: number, gap?: number)",
        "Tabs": "Tabs(tabs: string[], children: any[])",
        "Icon": "Icon(icon?: number, size?: number, label?: string, timer?: string)",
        "CharacterPortrait": "CharacterPortrait(unit?: string, size?: number)",
        "Slider": (
            "Slider(label: string, value: $binding<number>, min: number, max: number, "
            "step?: number)"
        ),
    }
    assert all(info.category in registry.CATEGORIES for info in registry.components(spec))
    assert all(info.example for info in registry.components(spec))


def test_derived_signatures_match_upstream_fixture_library() -> None:
    spec = registry.load_spec(FIXTURE_LIBRARY)
    derived = registry.derive_components(spec)
    for name, declared in cast(dict[str, dict[str, str]], spec["components"]).items():
        assert derived[name]["signature"] == declared["signature"]
        assert derived[name]["description"] == declared["description"]


def test_normalize_fixture_library_shapes() -> None:
    lib = registry.normalize(registry.load_spec(FIXTURE_LIBRARY))
    assert lib["root"] == "Stack"
    components = cast(dict[str, dict[str, Any]], lib["components"])
    assert list(cast(list[str], lib["componentOrder"]))[:2] == ["Stack", "Card"]
    button = {prop["name"]: prop for prop in components["Button"]["props"]}
    assert [prop["name"] for prop in components["Button"]["props"]] == [
        "label",
        "action",
        "variant",
        "share",
    ]
    assert button["label"] == {"name": "label", "required": True, "schema": {"kind": "string"}}
    assert button["action"]["schema"] == {"kind": "action", "any": True}
    assert button["share"]["schema"] == {"kind": "action", "names": ["CopyToClipboard", "OpenUrl"]}
    assert button["variant"]["schema"]["enum"] == ["primary", "secondary"]
    stack_children = components["Stack"]["props"][0]["schema"]
    assert stack_children["kind"] == "array"
    assert stack_children["items"]["kind"] == "component"
    assert "Card" in stack_children["items"]["names"]
    select_items = components["Select"]["props"][1]["schema"]
    assert select_items == {
        "kind": "array",
        "items": {"kind": "component", "names": ["SelectItem"]},
    }
    value = {prop["name"]: prop for prop in components["Input"]["props"]}["value"]
    assert value["binding"] is True
    functions = cast(dict[str, dict[str, Any]], lib["functions"])
    assert functions["Upper"]["params"][0]["name"] == "text"
    assert functions["Upper"]["returns"] == {"kind": "string"}
    assert "CopyToClipboard" in cast(dict[str, Any], lib["actions"])


def test_normalize_framecraft_constraints() -> None:
    lib = registry.normalize(registry.load_spec())
    components = cast(dict[str, dict[str, Any]], lib["components"])
    panel = {prop["name"]: prop for prop in components["Panel"]["props"]}
    assert panel["width"]["schema"] == {"kind": "number", "minimum": 160, "maximum": 600}
    assert panel["width"]["required"] is False
    text = {prop["name"]: prop for prop in components["Text"]["props"]}
    assert text["color"]["schema"]["format"] == "color"
    assert text["icon"]["schema"]["integer"] is True
    assert components["Checklist"]["category"] == "interactive"
    tools = cast(dict[str, dict[str, Any]], lib["tools"])
    assert list(tools) == [
        "player",
        "money",
        "bags",
        "items",
        "professions",
        "skills",
        "reputations",
        "quests",
        "durability",
        "equipment",
        "currencies",
        "auras",
        "cooldowns",
        "group",
        "lockouts",
        "location",
        "time",
        "stats",
        "pvp",
        "friends",
        "pet",
        "mail",
    ]
    assert tools["money"]["args"] == []
    names, item_ids = tools["items"]["args"]
    assert (names["name"], item_ids["name"]) == ("names", "itemIds")
    assert names["required"] is False and item_ids["required"] is False
    assert item_ids["schema"]["maxItems"] == 20
    functions = cast(dict[str, dict[str, Any]], lib["functions"])
    assert sorted(functions) == ["Duration", "Money", "Percent"]


def test_generated_files_are_current() -> None:
    build = _build_registry_module()
    for path, text in cast(
        dict[Path, str],
        build.outputs(config.LIBRARY_SPEC_PATH, config.GENERATED_LIBRARY_LUA),
    ).items():
        assert path.read_text(encoding="utf-8") == text, (
            f"{path.name} is stale; run: uv run python scripts/build_registry.py"
        )


@pytest.mark.parametrize("version", LUA_VERSIONS)
def test_generated_lua_loads_and_matches(version: str) -> None:
    host = LuaHost(cast(Any, version), groups=("library",))
    loaded = host.to_python(host.ns["FrameCraftLibrary"])
    assert loaded == _empty_lists_as_tables(registry.normalize(registry.load_spec()))


def _empty_lists_as_tables(value: object) -> object:
    """An empty Lua table reads back as {}: a tool without arguments has ``args = {}``."""
    if isinstance(value, list):
        items = cast(list[object], value)
        return [_empty_lists_as_tables(item) for item in items] if items else {}
    if isinstance(value, dict):
        mapping = cast(dict[str, object], value)
        return {key: _empty_lists_as_tables(item) for key, item in mapping.items()}
    return value


def _bad_root(spec: dict[str, Any]) -> None:
    spec["root"] = "Nope"


def _bad_type(spec: dict[str, Any]) -> None:
    spec["schema"]["$defs"]["Text"]["properties"]["content"]["type"] = "tuple"


def _bad_ref(spec: dict[str, Any]) -> None:
    spec["schema"]["$defs"]["Text"]["properties"]["content"] = {"$ref": "http://example.com/x"}


def _bad_category(spec: dict[str, Any]) -> None:
    spec["schema"]["$defs"]["Text"]["x-category"] = "weird"


@pytest.mark.parametrize("mutate", [_bad_root, _bad_type, _bad_ref, _bad_category])
def test_rejects_malformed_specs(mutate: Callable[[dict[str, Any]], None]) -> None:
    spec = registry.load_spec()
    mutate(spec)
    with pytest.raises(registry.RegistryError):
        registry.normalize(spec)
