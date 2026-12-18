"""Trusted serializer from plain Python data to Lua 5.1 source literals.

This is the only way FrameCraft turns data (model output, user text, registry JSON) into Lua
source. Every string becomes a double-quoted, pure-ASCII literal in which each byte outside
printable ASCII is a three-digit decimal escape. No input can close the literal, start a
comment or reach a long bracket, because quotes, backslashes and line breaks are always
escaped and no long-bracket form is ever emitted.
"""

from __future__ import annotations

import math
import re
from collections.abc import Mapping, Sequence
from typing import Final, cast

__all__ = ["LuaLiteralError", "dumps", "is_identifier", "quote"]

MAX_DEPTH: Final = 64
_MAX_SAFE_INTEGER: Final = 2**53
_IDENTIFIER: Final = re.compile(r"[A-Za-z_][A-Za-z0-9_]*\Z")
_KEYWORDS: Final = frozenset(
    {
        "and", "break", "do", "else", "elseif", "end", "false", "for", "function", "goto", "if",
        "in", "local", "nil", "not", "or", "repeat", "return", "then", "true", "until", "while",
    }
)  # fmt: skip
_SHORT_ESCAPES: Final[dict[int, str]] = {
    0x5C: "\\\\",
    0x22: '\\"',
    0x0A: "\\n",
    0x0D: "\\r",
    0x09: "\\t",
}


class LuaLiteralError(ValueError):
    """The value cannot be represented as a Lua 5.1 data literal."""


def is_identifier(name: str) -> bool:
    """True when ``name`` can be written as a bare Lua table key."""
    return _IDENTIFIER.match(name) is not None and name not in _KEYWORDS


def quote(text: str) -> str:
    """Return ``text`` as a Lua 5.1 string literal (UTF-8 bytes, ASCII-only source)."""
    try:
        data = text.encode("utf-8")
    except UnicodeEncodeError as exc:
        raise LuaLiteralError("string contains unpaired surrogates") from exc
    out: list[str] = ['"']
    for byte in data:
        short = _SHORT_ESCAPES.get(byte)
        if short is not None:
            out.append(short)
        elif 0x20 <= byte < 0x7F:
            out.append(chr(byte))
        else:
            out.append(f"\\{byte:03d}")
    out.append('"')
    return "".join(out)


def _number(value: int | float) -> str:
    if isinstance(value, int):
        if abs(value) > _MAX_SAFE_INTEGER:
            raise LuaLiteralError(f"integer {value} is outside the exact range of a Lua number")
        return str(value)
    if not math.isfinite(value):
        raise LuaLiteralError("NaN and infinity cannot be written as Lua literals")
    if value.is_integer() and abs(value) <= _MAX_SAFE_INTEGER:
        return str(int(value))
    return repr(value)


def _dump(value: object, indent: int, level: int, out: list[str]) -> None:
    if level > MAX_DEPTH:
        raise LuaLiteralError(f"value is nested deeper than {MAX_DEPTH} levels")
    match value:
        case None:
            raise LuaLiteralError("None (nil) cannot be stored in a Lua table literal")
        case bool():
            out.append("true" if value else "false")
        case int() | float():
            out.append(_number(value))
        case str():
            out.append(quote(value))
        case Mapping():
            items = cast(Mapping[object, object], value)
            if not items:
                out.append("{}")
                return
            pad = " " * (indent * (level + 1))
            out.append("{\n")
            for key, item in items.items():
                if not isinstance(key, str):
                    raise LuaLiteralError(f"table keys must be str, got {type(key).__name__}")
                out.append(pad)
                out.append(key if is_identifier(key) else f"[{quote(key)}]")
                out.append(" = ")
                _dump(item, indent, level + 1, out)
                out.append(",\n")
            out.append(" " * (indent * level))
            out.append("}")
        case Sequence() if not isinstance(value, bytes | bytearray | memoryview):
            items_seq = cast(Sequence[object], value)
            if not items_seq:
                out.append("{}")
                return
            pad = " " * (indent * (level + 1))
            out.append("{\n")
            for item in items_seq:
                out.append(pad)
                _dump(item, indent, level + 1, out)
                out.append(",\n")
            out.append(" " * (indent * level))
            out.append("}")
        case _:
            raise LuaLiteralError(f"cannot write {type(value).__name__} as a Lua literal")


def dumps(value: object, *, indent: int = 4, level: int = 0) -> str:
    """Serialize JSON-like data (bool, int, float, str, list/tuple, dict with str keys).

    The output is deterministic: dict order is preserved, formatting is fixed. ``level`` is
    the nesting level the literal starts at, for embedding in already indented source.
    """
    out: list[str] = []
    _dump(value, indent, level, out)
    return "".join(out)
