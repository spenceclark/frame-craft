"""The Lua literal serializer, checked against real Lua 5.1 (and 5.3/5.4)."""

from __future__ import annotations

import math
import random

import pytest

from framecraft.lua_literal import LuaLiteralError, dumps, is_identifier, quote
from framecraft.luart import LUA_VERSIONS, LuaHost, LuaVersion

ADVERSARIAL: list[str] = [
    "",
    "plain",
    'quote " inside',
    "back\\slash",
    "trailing backslash\\",
    '\\"',
    "line\nbreak",
    "carriage\rreturn",
    "crlf\r\n",
    "tab\there",
    "nul\x00byte",
    "nul then digits\x00123",
    "\x01\x02\x7f\x1b[0m",
    "]] long bracket close",
    "]==] and [==[ and --[[ comment",
    "-- comment\nos.exit()",
    '" .. os.execute("calc") .. "',
    '"\nend\nns.pwned = true\n--',
    "\\n not a newline",
    "\\065 not an A",
    "digits after escape \x07" + "7",
    "caf\u00e9 \u4e2d\u6587 \U0001f600 \u202e rtl",
    "\ufeffbom",
    "%s %d %q",
    "a" * 70000,
]


def _roundtrip(host: LuaHost, literal: str) -> object:
    return host.load_string("return " + literal, "literal")


@pytest.fixture(scope="module", params=LUA_VERSIONS)
def host(request: pytest.FixtureRequest) -> LuaHost:
    version: LuaVersion = request.param
    return LuaHost(version, groups=(), encoding=None)


@pytest.mark.parametrize("text", ADVERSARIAL, ids=range(len(ADVERSARIAL)))
def test_strings_survive_real_lua(host: LuaHost, text: str) -> None:
    literal = quote(text)
    assert literal.isascii()
    assert "\n" not in literal and "\r" not in literal
    assert _roundtrip(host, literal) == text.encode("utf-8")


def test_every_single_byte_value(host: LuaHost) -> None:
    for code in range(256):
        text = bytes([code]).decode("latin-1")
        assert _roundtrip(host, quote(text)) == text.encode("utf-8")


def test_random_strings(host: LuaHost) -> None:
    rng = random.Random(16001)
    alphabet = [
        '"',
        "\\",
        "\n",
        "\r",
        "]",
        "[",
        "=",
        "-",
        "0",
        "9",
        "\x00",
        "\u00e9",
        "\U0001f600",
        "a",
    ]
    for _ in range(300):
        text = "".join(rng.choice(alphabet) for _ in range(rng.randint(0, 40)))
        assert _roundtrip(host, quote(text)) == text.encode("utf-8")


def test_nested_structure_roundtrip() -> None:
    value: dict[str, object] = {
        "schemaVersion": 1,
        "revision": "r-1",
        "panels": [
            {"id": "a", "title": 'T "x"', "source": 'root = Panel("]]", [a])\na = Text("\\")'},
            {"id": "b", "title": "", "source": "x"},
        ],
        "not an identifier": True,
        "end": 1.5,
        "empty": {},
    }
    for version in LUA_VERSIONS:
        plain = LuaHost(version, groups=())
        result = plain.to_python(plain.load_string("return " + dumps(value), "literal"))
        assert result == value


def test_output_is_deterministic() -> None:
    value: dict[str, object] = {"b": [1, 2, {"c": "d"}], "a": "x"}
    assert dumps(value) == dumps(value)
    expected = "\n".join(
        [
            "{",
            "    b = {",
            "        1,",
            "        2,",
            "        {",
            '            c = "d",',
            "        },",
            "    },",
            '    a = "x",',
            "}",
        ]
    )
    assert dumps(value) == expected


def test_numbers() -> None:
    assert dumps(3) == "3"
    assert dumps(3.0) == "3"
    assert dumps(-0.5) == "-0.5"
    assert dumps(True) == "true"
    host = LuaHost("5.1", groups=())
    assert host.load_string("return " + dumps(1e300), "n") == 1e300
    assert host.load_string("return " + dumps(1.0000000000000002), "n") == 1.0000000000000002


@pytest.mark.parametrize(
    "bad",
    [None, [1, None], math.nan, math.inf, 2**60, {1: "x"}, b"bytes", {"a": object()}, "\ud800"],
    ids=["none", "none-in-list", "nan", "inf", "bigint", "int-key", "bytes", "object", "surrogate"],
)
def test_rejects_unrepresentable(bad: object) -> None:
    with pytest.raises(LuaLiteralError):
        dumps(bad)


def test_rejects_excessive_depth() -> None:
    value: list[object] = []
    for _ in range(100):
        value = [value]
    with pytest.raises(LuaLiteralError):
        dumps(value)


def test_identifier_rules() -> None:
    assert is_identifier("title")
    assert is_identifier("_x9")
    assert not is_identifier("end")
    assert not is_identifier("goto")
    assert not is_identifier("9x")
    assert not is_identifier("a-b")
    assert not is_identifier("a\n")
    assert not is_identifier("")
