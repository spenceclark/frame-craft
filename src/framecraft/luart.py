"""Sandboxed Lua host for the shared Lua tree (docs/contracts.md section 2).

Loads the `files.txt` load-order lists into an embedded PUC Lua (via lupa) the same way
WoW loads the addon: each file is a chunk called with ``("FrameCraft", ns)``.

Command line::

    uv run python -m framecraft.luart script.lua [--lua 5.4] [--groups openui,library]
"""

from __future__ import annotations

import argparse
import importlib
import sys
from collections.abc import Iterable, Mapping, Sequence
from pathlib import Path
from typing import Any, Final, Literal, cast

from framecraft import config

type LuaVersion = Literal["5.1", "5.3", "5.4"]
type Json = None | bool | int | float | str | list[Json] | dict[str, Json]

LUA_VERSIONS: Final[tuple[LuaVersion, ...]] = ("5.1", "5.3", "5.4")
GROUPS: Final[tuple[str, ...]] = ("openui", "library", "framecraft", "testing")
DEFAULT_GROUPS: Final[tuple[str, ...]] = ("openui", "library", "framecraft")
ADDON_NAME: Final = config.ADDON_NAME

_MODULES: Final[dict[str, str]] = {"5.1": "lupa.lua51", "5.3": "lupa.lua53", "5.4": "lupa.lua54"}

# Globals removed after the host captured its own chunk loader. Shared Lua may not use them.
_STRIPPED_GLOBALS: Final[tuple[str, ...]] = (
    "os",
    "io",
    "debug",
    "package",
    "require",
    "dofile",
    "loadfile",
    "load",
    "loadstring",
    "module",
    "newproxy",
    "collectgarbage",
)

_API_NAMES: Final = ("compile", "newtable", "len", "set", "keys", "invoke", "strip", "same")

_BOOTSTRAP: Final = """
local loader = loadstring or load
local stripped = ...
local api = {}
function api.compile(src, name)
    local fn, err = loader(src, name)
    if not fn then error(err, 0) end
    return fn
end
function api.newtable() return {} end
function api.len(t) return #t end
-- Identity of two Lua values. Two Python proxies of one table do not compare equal in lupa.
function api.same(a, b) return rawequal(a, b) end
function api.set(t, k, v) t[k] = v end
function api.keys(t)
    local out, n = {}, 0
    for k in pairs(t) do n = n + 1; out[n] = k end
    return out, n
end
function api.invoke(obj, name, ...)
    local fn = obj[name]
    if type(fn) ~= "function" then error("no method '" .. tostring(name) .. "'", 0) end
    return fn(obj, ...)
end
function api.strip()
    for i = 1, #stripped do _G[stripped[i]] = nil end
    if string then string.dump = nil end
end
return api
"""


class LuaHostError(RuntimeError):
    """The Lua host could not load or run something (wraps lupa errors with file context)."""


def read_file_list(directory: Path) -> list[Path]:
    """Read a ``files.txt`` load-order list. Missing list means no files."""
    listing = directory / "files.txt"
    if not listing.is_file():
        return []
    files: list[Path] = []
    for raw in listing.read_text(encoding="utf-8").splitlines():
        name = raw.split("#", 1)[0].strip()
        if name:
            files.append(directory / name)
    return files


def group_files(group: str) -> list[Path]:
    """Lua files of one load group, in load order."""
    match group:
        case "openui":
            return read_file_list(config.LUA_DIR / "openui")
        case "library":
            path = config.GENERATED_LIBRARY_LUA
            return [path] if path.is_file() else []
        case "framecraft":
            return read_file_list(config.LUA_DIR / "framecraft")
        case "testing":
            return read_file_list(config.LUA_DIR / "testing")
        case _:
            raise ValueError(f"unknown Lua group {group!r}; expected one of {GROUPS}")


class LuaHost:
    """One sandboxed Lua state with the shared namespace table ``ns``."""

    def __init__(
        self,
        version: LuaVersion = "5.1",
        groups: Iterable[str] = DEFAULT_GROUPS,
        *,
        encoding: str | None = "utf-8",
        max_memory: int | None = 256 * 1024 * 1024,
    ) -> None:
        module = importlib.import_module(_MODULES[version])
        self.version: LuaVersion = version
        self._encoding = encoding
        self._lua_error: type[Exception] = module.LuaError
        self._lua_type: Any = module.lua_type
        self._runtime: Any = module.LuaRuntime(
            encoding=encoding,
            unpack_returned_tuples=True,
            register_eval=False,
            register_builtins=False,
            max_memory=max_memory,
        )
        stripped = self._runtime.table_from(list(_STRIPPED_GLOBALS))
        api: Any = self._runtime.execute(_BOOTSTRAP, stripped)
        self._fn: dict[str, Any] = {name: api[self._text(name)] for name in _API_NAMES}
        self._fn["strip"]()
        self.ns: Any = self._fn["newtable"]()
        self.loaded: list[Path] = []
        for group in groups:
            for path in group_files(group):
                self.load_file(path)

    # -- loading -------------------------------------------------------------------------

    def load_file(self, path: Path, *extra_args: object) -> Any:
        """Run a Lua file as a chunk with ``("FrameCraft", ns, *extra_args)``."""
        try:
            name = path.resolve().relative_to(config.REPO_ROOT).as_posix()
        except ValueError:
            name = path.name
        result = self.load_string(path.read_text(encoding="utf-8"), name, *extra_args)
        self.loaded.append(path)
        return result

    def load_string(self, source: str, name: str, *extra_args: object) -> Any:
        """Compile trusted Lua source and call it with ``("FrameCraft", ns, *extra_args)``."""
        try:
            chunk = self._fn["compile"](self._text(source), self._text("@" + name))
            return chunk(self._text(ADDON_NAME), self.ns, *extra_args)
        except self._lua_error as exc:
            raise LuaHostError(f"{name}: {exc}") from exc

    def _text(self, text: str) -> str | bytes:
        """Python text as a Lua string (bytes when the runtime has no string encoding)."""
        return text.encode("utf-8") if self._encoding is None else text

    # -- calling -------------------------------------------------------------------------

    def get(self, dotted: str) -> Any:
        """Look up ``a.b.c`` under ``ns``. Returns None when any step is missing."""
        value: Any = self.ns
        for part in dotted.split("."):
            if value is None or self._lua_type(value) != "table":
                return None
            value = value[self._text(part)]
        return value

    def call(self, dotted: str, *args: object) -> Any:
        """Call the function at ``ns.<dotted>`` with the given arguments."""
        fn = self.get(dotted)
        if fn is None:
            raise LuaHostError(f"ns.{dotted} is not defined (is the Lua group loaded?)")
        try:
            return fn(*args)
        except self._lua_error as exc:
            raise LuaHostError(f"ns.{dotted}: {exc}") from exc

    def method(self, obj: Any, name: str, *args: object) -> Any:
        """Call ``obj:name(...)``."""
        try:
            return self._fn["invoke"](obj, self._text(name), *args)
        except self._lua_error as exc:
            raise LuaHostError(f":{name}: {exc}") from exc

    def function(self, source: str, name: str = "inline") -> Any:
        """Compile a trusted Lua expression (for example ``function(a) return a end``)."""
        try:
            return self._fn["compile"](self._text("return " + source), self._text("@" + name))()
        except self._lua_error as exc:
            raise LuaHostError(f"{name}: {exc}") from exc

    # -- data conversion -----------------------------------------------------------------

    def _null(self) -> Any:
        return self.get("OpenUI.null")

    def to_lua(self, value: object) -> Any:
        """Convert JSON-like Python data to Lua. ``None`` becomes ``OpenUI.null`` when loaded.

        Lists become 1-based tables, marked through ``OpenUI.array`` when the runtime has it.
        """
        match value:
            case None:
                return self._null()
            case bool() | int() | float() | str() | bytes():
                return value
            case Mapping():
                table = self._fn["newtable"]()
                for key, item in cast(Mapping[object, object], value).items():
                    if not isinstance(key, str):
                        raise TypeError(f"table keys must be strings, got {type(key).__name__}")
                    converted = self.to_lua(item)
                    if converted is not None:
                        self._fn["set"](table, key, converted)
                return table
            case Sequence():
                table = self._fn["newtable"]()
                for index, item in enumerate(cast(Sequence[object], value), start=1):
                    converted = self.to_lua(item)
                    if converted is None:
                        raise TypeError("None inside a list needs OpenUI.null; load group 'openui'")
                    self._fn["set"](table, index, converted)
                marker = self.get("OpenUI.array")
                return marker(table) if marker is not None else table
            case _:
                raise TypeError(f"cannot convert {type(value).__name__} to Lua")

    def to_python(self, value: Any) -> Json:
        """Convert Lua data to JSON-like Python. ``OpenUI.null`` becomes ``None``."""
        return self._to_python(value, self._null(), self.get("OpenUI.isArray"), 0)

    def _to_python(self, value: Any, null: Any, is_array: Any, depth: int) -> Json:
        if depth > 200:
            raise LuaHostError("Lua value is nested too deeply (cycle?)")
        if value is None or isinstance(value, bool | str):
            return value
        if isinstance(value, bytes):
            return value.decode("utf-8", errors="replace")
        if isinstance(value, int):
            return value
        if isinstance(value, float):
            return int(value) if value.is_integer() and abs(value) < 2**53 else value
        kind = self._lua_type(value)
        if kind != "table":
            raise LuaHostError(f"cannot convert Lua {kind} to Python")
        if null is not None and self._fn["same"](value, null):
            return None
        length = int(self._fn["len"](value))
        if length > 0 or (is_array is not None and is_array(value)):
            return [
                self._to_python(value[i], null, is_array, depth + 1) for i in range(1, length + 1)
            ]
        out: dict[str, Json] = {}
        keys, count = self._fn["keys"](value)
        for i in range(1, int(count) + 1):
            key = keys[i]
            if isinstance(key, bytes):
                key = key.decode("utf-8", errors="replace")
            if isinstance(key, float) and key.is_integer():
                key = int(key)
            out[str(key)] = self._to_python(value[keys[i]], null, is_array, depth + 1)
        return out


def _main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="python -m framecraft.luart", description=__doc__)
    parser.add_argument("script", type=Path, help="Lua file to run with (addonName, ns)")
    parser.add_argument("--lua", choices=LUA_VERSIONS, default="5.1")
    parser.add_argument("--groups", default=",".join(DEFAULT_GROUPS), help="comma separated")
    args = parser.parse_args(argv)
    groups = [g for g in cast(str, args.groups).split(",") if g]
    try:
        host = LuaHost(cast(LuaVersion, args.lua), groups)
        host.load_file(cast(Path, args.script))
    except LuaHostError as exc:
        print(f"lua error: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(_main())
