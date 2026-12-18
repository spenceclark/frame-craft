"""Collects ``tests/lua/**/test_*.lua`` as pytest cases (docs/contracts.md section 8).

Each Lua test file is a chunk called with ``("FrameCraft", ns, T)``::

    -- groups: openui
    local _, ns, T = ...
    T.test("lexes a string", function()
        T.eq(ns.OpenUI.Lexer.something('"a"'), { "a" })
    end)

Every ``T.test`` becomes one pytest case per Lua version (5.1, 5.3, 5.4). Header lines:

    -- groups: openui,library,framecraft,testing     (default: all four; empty means none)
    -- load: tests/lua/addon/wow_stubs.lua, addon/FrameCraft/files.txt
"""
# pytest's collector constructors are typed with **kw: Unknown; nothing to narrow here.
# pyright: reportUnknownMemberType=false

from __future__ import annotations

from collections.abc import Iterator
from pathlib import Path
from typing import Any, cast

import pytest

from framecraft import config
from framecraft.luart import (
    GROUPS,
    LUA_VERSIONS,
    LuaHost,
    LuaHostError,
    LuaVersion,
    read_file_list,
)

_HARNESS = r"""
local _, ns = ...
local T = { tests = {} }

local function describe(v, depth)
    depth = depth or 0
    local tv = type(v)
    if tv == "string" then return string.format("%q", v) end
    if tv ~= "table" then return tostring(v) end
    if ns.OpenUI and v == ns.OpenUI.null then return "null" end
    if depth > 6 then return "{...}" end
    local parts, n = {}, 0
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    for i = 1, #keys do
        n = n + 1
        parts[n] = tostring(keys[i]) .. "=" .. describe(v[keys[i]], depth + 1)
    end
    return "{" .. table.concat(parts, ", ") .. "}"
end

local function deepEqual(a, b, seen)
    if a == b then return true end
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    seen = seen or {}
    if seen[a] == b then return true end
    seen[a] = b
    for k, v in pairs(a) do
        if not deepEqual(v, b[k], seen) then return false end
    end
    for k in pairs(b) do
        if a[k] == nil then return false end
    end
    return true
end

T.describe = describe
T.deepEqual = deepEqual

function T.test(name, fn)
    T.tests[#T.tests + 1] = { name = name, fn = fn }
end

function T.fail(msg)
    error("FAIL: " .. tostring(msg), 2)
end

function T.ok(value, msg)
    if not value then error("FAIL: " .. (msg or "expected a truthy value"), 2) end
end

function T.eq(actual, expected, msg)
    if not deepEqual(actual, expected) then
        error("FAIL: " .. (msg and (msg .. ": ") or "") ..
            "expected " .. describe(expected) .. "\n     got " .. describe(actual), 2)
    end
end

function T.raises(fn, msg)
    local ok = pcall(fn)
    if ok then error("FAIL: " .. (msg or "expected an error"), 2) end
end

function T.count() return #T.tests end
function T.name(i) return T.tests[i].name end
function T.run(i)
    local ok, err = pcall(T.tests[i].fn)
    if ok then return true, "" end
    return false, tostring(err)
end
return T
"""


def _header(path: Path) -> tuple[list[str], list[Path]]:
    """Read the leading ``-- groups:`` and ``-- load:`` comment lines of a Lua test file.

    ``-- load:`` lists repo-relative Lua files loaded in order after the groups; an entry
    that names a ``files.txt`` loads every file of that list.
    """
    groups: list[str] | None = None
    extra: list[Path] = []
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line.startswith("--"):
            break
        if line.startswith("-- groups:"):
            groups = [g.strip() for g in line[len("-- groups:") :].split(",") if g.strip()]
        elif line.startswith("-- load:"):
            for entry in line[len("-- load:") :].split(","):
                if not entry.strip():
                    continue
                target = config.REPO_ROOT / entry.strip()
                if target.name == "files.txt":
                    extra.extend(read_file_list(target.parent))
                else:
                    extra.append(target)
    return (list(GROUPS) if groups is None else groups), extra


class LuaFailure(Exception):
    """A Lua test failed; the message is the Lua error text."""


class LuaTestItem(pytest.Item):
    def __init__(self, *, harness: Any, index: int, load_error: str | None, **kwargs: Any) -> None:
        super().__init__(**kwargs)
        self._harness = harness
        self._index = index
        self._load_error = load_error

    def runtest(self) -> None:
        if self._load_error is not None:
            raise LuaFailure(self._load_error)
        ok, message = cast(tuple[bool, str], self._harness.run(self._index))
        if not ok:
            raise LuaFailure(message)

    def repr_failure(self, excinfo: pytest.ExceptionInfo[BaseException], style: Any = None) -> str:
        if isinstance(excinfo.value, LuaFailure):
            return str(excinfo.value)
        return str(super().repr_failure(excinfo))

    def reportinfo(self) -> tuple[Path, int | None, str]:
        return self.path, None, self.name


class LuaTestFile(pytest.File):
    def collect(self) -> Iterator[LuaTestItem]:
        groups, extra = _header(self.path)
        for version in LUA_VERSIONS:
            yield from self._collect_version(version, groups, extra)

    def _collect_version(
        self, version: LuaVersion, groups: list[str], extra: list[Path]
    ) -> Iterator[LuaTestItem]:
        try:
            host = LuaHost(version, groups)
            for path in extra:
                host.load_file(path)
            harness = host.load_string(_HARNESS, "tests/lua/harness")
            host.load_file(self.path, harness)
        except LuaHostError as exc:
            yield LuaTestItem.from_parent(
                self, name=f"load[{version}]", harness=None, index=0, load_error=str(exc)
            )
            return
        for index in range(1, int(harness.count()) + 1):
            name = cast(str, harness.name(index))
            yield LuaTestItem.from_parent(
                self, name=f"{name}[{version}]", harness=harness, index=index, load_error=None
            )


def pytest_collect_file(parent: pytest.Collector, file_path: Path) -> LuaTestFile | None:
    if file_path.suffix == ".lua" and file_path.name.startswith("test_"):
        return LuaTestFile.from_parent(parent, path=file_path)
    return None
