"""The shared component registry (docs/contracts.md section 3).

Reads an OpenUI LibrarySpec (vendor/openui-spec/prompt.md section 2), derives component
signatures, and converts the JSON Schema into the normalized library table that the Lua
runtime validates against. ``scripts/build_registry.py`` uses this to write
``lua/generated/Library.lua``.
"""

from __future__ import annotations

import json
import re
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Final, cast

from framecraft import config, lua_literal

__all__ = [
    "ComponentInfo",
    "RegistryError",
    "component_signature",
    "components",
    "derive_components",
    "load_spec",
    "normalize",
    "render_lua_module",
]

type Spec = Mapping[str, Any]
type Schema = Mapping[str, Any]

BUILTIN_ACTION_REFS: Final = frozenset({"ActionExpression", "OpenUrl", "ToAssistant"})
CATEGORIES: Final = ("layout", "display", "interactive", "game")
_REF_PREFIX: Final = "#/$defs/"
_BINDING: Final = re.compile(r"(\w+)\??: \$binding<")
_COPIED_STRING_KEYS: Final = ("maxLength", "minLength", "format")
_COPIED_NUMBER_KEYS: Final = ("minimum", "maximum")


class RegistryError(ValueError):
    """The LibrarySpec is malformed or uses a schema feature the registry does not support."""


@dataclass(frozen=True)
class ComponentInfo:
    """One component as the prompt and the design-assistant tools see it."""

    name: str
    signature: str
    description: str
    category: str
    example: str | None = None


def load_spec(path: Path | None = None) -> dict[str, Any]:
    """Load a LibrarySpec JSON document (default: FrameCraft's own library)."""
    target = config.LIBRARY_SPEC_PATH if path is None else path
    data: object = json.loads(target.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise RegistryError(f"{target}: a LibrarySpec must be a JSON object")
    spec = cast(dict[str, Any], data)
    _schema(spec)
    return spec


# -- schema access -------------------------------------------------------------------------


def _mapping(value: object, what: str) -> Mapping[str, Any]:
    if not isinstance(value, Mapping):
        raise RegistryError(f"{what} must be an object")
    return cast(Mapping[str, Any], value)


def _schema(spec: Spec) -> Schema:
    return _mapping(spec.get("schema"), "LibrarySpec.schema")


def _defs(spec: Spec) -> Mapping[str, Any]:
    return _mapping(_schema(spec).get("$defs", {}), "schema.$defs")


def _component_names(spec: Spec) -> list[str]:
    return list(_mapping(_schema(spec).get("properties", {}), "schema.properties"))


def _action_names(spec: Spec) -> set[str]:
    declared = _mapping(_schema(spec).get("actions", {}), "schema.actions")
    return set(declared) | BUILTIN_ACTION_REFS


def _ref_name(node: Schema) -> str | None:
    ref = node.get("$ref")
    if ref is None:
        return None
    if not isinstance(ref, str) or not ref.startswith(_REF_PREFIX):
        raise RegistryError(f"unsupported $ref {ref!r}; only {_REF_PREFIX}Name is supported")
    return ref[len(_REF_PREFIX) :]


def _component_def(spec: Spec, name: str) -> Schema:
    defs = _defs(spec)
    if name not in defs:
        raise RegistryError(f"component {name!r} has no $defs entry")
    return _mapping(defs[name], f"$defs.{name}")


def _props(definition: Schema, what: str) -> tuple[Mapping[str, Any], frozenset[str]]:
    properties = _mapping(definition.get("properties", {}), f"{what}.properties")
    required_raw: object = definition.get("required", [])
    if not isinstance(required_raw, list):
        raise RegistryError(f"{what}.required must be a list")
    return properties, frozenset(str(item) for item in cast(list[object], required_raw))


# -- normalization -------------------------------------------------------------------------


def _normalize_schema(spec: Spec, node: object, where: str, depth: int = 0) -> dict[str, object]:
    if depth > 32:
        raise RegistryError(f"{where}: schema is nested too deeply (recursive $ref?)")
    schema = _mapping(node, where)
    components = _component_names(spec)
    actions = _action_names(spec)

    ref = _ref_name(schema)
    if ref is not None:
        if ref in components:
            return {"kind": "component", "names": [ref]}
        if ref in actions:
            return (
                {"kind": "action", "any": True}
                if ref == "ActionExpression"
                else {
                    "kind": "action",
                    "names": [ref],
                }
            )
        defs = _defs(spec)
        if ref not in defs:
            raise RegistryError(f"{where}: $ref to unknown definition {ref!r}")
        return _normalize_schema(spec, defs[ref], f"$defs.{ref}", depth + 1)

    for union_key in ("anyOf", "oneOf"):
        if union_key in schema:
            raw_options: object = schema[union_key]
            if not isinstance(raw_options, list) or not raw_options:
                raise RegistryError(f"{where}.{union_key} must be a non-empty list")
            options = [
                _normalize_schema(spec, option, f"{where}.{union_key}[{index}]", depth + 1)
                for index, option in enumerate(cast(list[object], raw_options))
            ]
            return _merge_union(options)

    out: dict[str, object] = {}
    kind: object = schema.get("type")
    match kind:
        case "string":
            out["kind"] = "string"
            for key in _COPIED_STRING_KEYS:
                if key in schema:
                    out[key] = schema[key]
        case "number" | "integer":
            out["kind"] = "number"
            if kind == "integer":
                out["integer"] = True
            for key in _COPIED_NUMBER_KEYS:
                if key in schema:
                    out[key] = schema[key]
        case "boolean":
            out["kind"] = "boolean"
        case "array":
            out["kind"] = "array"
            if "items" in schema:
                out["items"] = _normalize_schema(spec, schema["items"], f"{where}.items", depth + 1)
            for key in ("maxItems", "minItems"):
                if key in schema:
                    out[key] = schema[key]
        case "object":
            out["kind"] = "object"
            if "properties" in schema:
                properties = _mapping(schema["properties"], f"{where}.properties")
                out["properties"] = {
                    name: _normalize_schema(spec, sub, f"{where}.{name}", depth + 1)
                    for name, sub in properties.items()
                }
                required: object = schema.get("required", [])
                if isinstance(required, list) and required:
                    out["required"] = [str(item) for item in cast(list[object], required)]
        case None:
            out["kind"] = "any"
        case _:
            raise RegistryError(f"{where}: unsupported schema type {kind!r}")
    if "enum" in schema:
        out["enum"] = list(cast(Sequence[object], schema["enum"]))
    if "const" in schema:
        out["const"] = schema["const"]
    return out


def _merge_union(options: list[dict[str, object]]) -> dict[str, object]:
    kinds = {cast(str, option["kind"]) for option in options}
    if kinds == {"component"}:
        names: list[str] = []
        for option in options:
            names.extend(cast(list[str], option["names"]))
        return {"kind": "component", "names": names}
    if kinds == {"action"}:
        if any(option.get("any") for option in options):
            return {"kind": "action", "any": True}
        action_names: list[str] = []
        for option in options:
            action_names.extend(cast(list[str], option["names"]))
        return {"kind": "action", "names": action_names}
    if len(options) == 1:
        return options[0]
    return {"kind": "anyOf", "options": options}


def _normalize_props(
    spec: Spec, definition: Schema, what: str, bindings: frozenset[str] = frozenset()
) -> list[dict[str, object]]:
    properties, required = _props(definition, what)
    props: list[dict[str, object]] = []
    for name, sub in properties.items():
        prop: dict[str, object] = {
            "name": name,
            "required": name in required,
            "schema": _normalize_schema(spec, sub, f"{what}.{name}"),
        }
        sub_map = _mapping(sub, f"{what}.{name}")
        if "default" in sub_map and sub_map["default"] is not None:
            prop["default"] = sub_map["default"]
        if name in bindings:
            prop["binding"] = True
        props.append(prop)
    return props


def _declared_bindings(spec: Spec, name: str) -> frozenset[str]:
    """Binding props are only visible in the declared signature (prompt.md section 2.3)."""
    declared = spec.get("components")
    if not isinstance(declared, Mapping):
        return frozenset()
    entry = cast(Mapping[str, Any], declared).get(name)
    if not isinstance(entry, Mapping):
        return frozenset()
    signature = cast(Mapping[str, Any], entry).get("signature")
    return frozenset(_BINDING.findall(signature)) if isinstance(signature, str) else frozenset()


def normalize(spec: Spec) -> dict[str, object]:
    """Convert a LibrarySpec to the normalized library table of contracts section 3."""
    names = _component_names(spec)
    components_out: dict[str, object] = {}
    for name in names:
        definition = _component_def(spec, name)
        entry: dict[str, object] = {
            "name": name,
            "description": str(definition.get("description", "")),
            "props": _normalize_props(
                spec, definition, f"$defs.{name}", _declared_bindings(spec, name)
            ),
        }
        category = definition.get("x-category")
        if category is not None:
            if category not in CATEGORIES:
                raise RegistryError(f"$defs.{name}: x-category must be one of {CATEGORIES}")
            entry["category"] = category
        components_out[name] = entry

    out: dict[str, object] = {}
    for key in ("id", "version", "root"):
        value = spec.get(key)
        if value is not None:
            out[key] = str(value)
    root = spec.get("root")
    if root is not None and root not in names:
        raise RegistryError(f"root {root!r} is not a component of the library")
    out["componentOrder"] = names
    out["components"] = components_out

    functions_out: dict[str, object] = {}
    for name, raw in _mapping(_schema(spec).get("functions", {}), "schema.functions").items():
        function = _mapping(raw, f"functions.{name}")
        params = _mapping(function.get("params", {}), f"functions.{name}.params")
        fn_entry: dict[str, object] = {
            "params": _normalize_props(spec, params, f"functions.{name}.params")
        }
        if "returns" in function:
            fn_entry["returns"] = _normalize_schema(
                spec, function["returns"], f"functions.{name}.returns"
            )
        functions_out[name] = fn_entry
    out["functions"] = functions_out

    actions_out: dict[str, object] = {}
    for name, raw in _mapping(_schema(spec).get("actions", {}), "schema.actions").items():
        action = _mapping(raw, f"actions.{name}")
        params = _mapping(action.get("params", {}), f"actions.{name}.params")
        actions_out[name] = {"params": _normalize_props(spec, params, f"actions.{name}.params")}
    out["actions"] = actions_out

    tools = spec.get("tools")
    if tools is not None:
        if not isinstance(tools, list):
            raise RegistryError("tools must be a list of tool descriptors")
        tools_out: dict[str, object] = {}
        for index, raw in enumerate(cast(list[object], tools)):
            tool = _mapping(raw, f"tools[{index}]")
            name = tool.get("name")
            if not isinstance(name, str) or not re.fullmatch(r"[a-z][A-Za-z0-9]*", name):
                raise RegistryError(f"tools[{index}].name must be a camelCase identifier")
            if name in tools_out:
                raise RegistryError(f"tools[{index}]: duplicate tool {name!r}")
            input_schema = _mapping(tool.get("inputSchema", {}), f"tools.{name}.inputSchema")
            tools_out[name] = {
                "name": name,
                "args": _normalize_props(spec, input_schema, f"tools.{name}.inputSchema"),
            }
        out["tools"] = tools_out
    return out


# -- signatures (prompt.md section 5.1) ----------------------------------------------------


def _type_text(spec: Spec, node: object, where: str, *, in_array: bool = False) -> str:
    schema = _mapping(node, where)
    components = _component_names(spec)
    actions = _action_names(spec)

    ref = _ref_name(schema)
    if ref is not None:
        if ref in components:
            return "any"  # component slots print as any, as in the upstream fixture library
        if ref == "ActionExpression":
            return ref
        if ref in actions:
            return "@" + ref
        resolved = _normalize_schema(spec, schema, where)
        return "any" if resolved["kind"] == "component" else ref

    for union_key in ("anyOf", "oneOf"):
        if union_key in schema:
            options = cast(list[object], schema[union_key])
            refs = [_ref_name(_mapping(option, where)) for option in options]
            if all(ref is not None and ref in components for ref in refs):
                return "any"
            text = " | ".join(_type_text(spec, option, where) for option in options)
            return f"({text})" if in_array and len(options) > 1 else text

    if "enum" in schema:
        return " | ".join(json.dumps(item, ensure_ascii=False) for item in schema["enum"])
    if "const" in schema:
        return json.dumps(schema["const"], ensure_ascii=False)
    match schema.get("type"):
        case "string":
            return "string"
        case "number" | "integer":
            return "number"
        case "boolean":
            return "boolean"
        case "array":
            if "items" not in schema:
                return "any[]"
            return _type_text(spec, schema["items"], f"{where}.items", in_array=True) + "[]"
        case "object":
            properties = schema.get("properties")
            if not isinstance(properties, Mapping) or not properties:
                return "{}"
            fields = ", ".join(
                f"{name}: {_type_text(spec, sub, f'{where}.{name}')}"
                for name, sub in cast(Mapping[str, Any], properties).items()
            )
            return "{" + fields + "}"
        case _:
            return "any"


def component_signature(spec: Spec, name: str) -> str:
    """Derive ``Name(prop: type, optional?: type)`` from the validation schema."""
    definition = _component_def(spec, name)
    properties, required = _props(definition, f"$defs.{name}")
    bindings = _declared_bindings(spec, name)
    parts: list[str] = []
    for prop, sub in properties.items():
        kind = _type_text(spec, sub, f"$defs.{name}.{prop}")
        if prop in bindings:
            kind = f"$binding<{kind}>"
        parts.append(f"{prop}{'' if prop in required else '?'}: {kind}")
    return f"{name}({', '.join(parts)})"


def derive_components(spec: Spec) -> dict[str, dict[str, str]]:
    """The LibrarySpec ``components`` section rebuilt from the schema (schema wins)."""
    out: dict[str, dict[str, str]] = {}
    for name in _component_names(spec):
        definition = _component_def(spec, name)
        out[name] = {
            "signature": component_signature(spec, name),
            "description": str(definition.get("description", "")),
        }
    return out


def components(spec: Spec) -> list[ComponentInfo]:
    """Every component in library order, for prompts and read-only tools."""
    infos: list[ComponentInfo] = []
    for name in _component_names(spec):
        definition = _component_def(spec, name)
        example = definition.get("x-example")
        infos.append(
            ComponentInfo(
                name=name,
                signature=component_signature(spec, name),
                description=str(definition.get("description", "")),
                category=str(definition.get("x-category", "display")),
                example=example if isinstance(example, str) else None,
            )
        )
    return infos


# -- Lua output ----------------------------------------------------------------------------


def render_lua_module(spec: Spec, *, target: str = "FrameCraftLibrary") -> str:
    """The generated Lua file that assigns the normalized library to ``ns.<target>``."""
    if not lua_literal.is_identifier(target):
        raise RegistryError(f"{target!r} is not a Lua identifier")
    body = lua_literal.dumps(normalize(spec))
    return (
        "-- Generated by scripts/build_registry.py from library/library-spec.json. Do not edit.\n"
        "local _, ns = ...\n"
        f"ns.{target} = {body}\n"
    )
