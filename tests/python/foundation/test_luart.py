"""LuaHost data conversion."""

from __future__ import annotations

import pytest

from framecraft.luart import LUA_VERSIONS, LuaHost, LuaVersion


@pytest.mark.parametrize("version", LUA_VERSIONS)
def test_null_round_trips_as_none(version: LuaVersion) -> None:
    host = LuaHost(version, groups=("openui",))
    data: dict[str, object] = {
        "a": None,
        "list": [1, None, "x"],
        "nested": {"empty": [], "obj": {}},
    }

    assert host.to_python(host.to_lua(data)) == data
    assert host.to_python(host.get("OpenUI.null")) is None


@pytest.mark.parametrize("version", LUA_VERSIONS)
def test_null_inside_a_lua_built_table_is_none(version: LuaVersion) -> None:
    host = LuaHost(version, groups=("openui",))
    result = host.function("function(OpenUI) return { v = OpenUI.null, t = {} } end")(
        host.get("OpenUI")
    )

    assert host.to_python(result) == {"v": None, "t": {}}
