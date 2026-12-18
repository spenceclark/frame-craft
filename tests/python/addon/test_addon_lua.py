"""The packaged addon, loaded the way the game loads it: every file of the built ``.toc`` in
order, as a chunk called with ``("FrameCraft", ns)``, against the WoW API stubs.

These run on the real repository sources, so they also cover whatever the other workstreams
have put into ``lua/openui`` and ``lua/framecraft`` at the moment. A shared file that fails to
load is tolerated here (the game would log the error and carry on with the next file); the
addon's own files must load cleanly and must still show something after login.
"""

from __future__ import annotations

from pathlib import Path
from typing import Any, cast

import pytest
from scripts import package_addon

from framecraft import config
from framecraft.luart import LUA_VERSIONS, LuaHost, LuaHostError, LuaVersion

STUBS = config.REPO_ROOT / "tests" / "lua" / "addon" / "wow_stubs.lua"
ADDON_FILES = {item.name for item in config.ADDON_SRC_DIR.glob("*.lua")}

_GLOBAL_NAMES = (
    "function() local t = {} for k in pairs(_G) do t[#t + 1] = tostring(k) end return t end"
)

_LOGIN = """function()
    WowStubs.fire("ADDON_LOADED", "SomeOtherAddon")
    WowStubs.fire("ADDON_LOADED", "FrameCraft")
    WowStubs.fire("PLAYER_LOGIN")
    WowStubs.fire("PLAYER_ENTERING_WORLD")
    WowStubs.advance(1)
end"""

_VISIBLE_WINDOWS = """function(ns)
    local n = 0
    for _, root in pairs(ns.FrameCraft.Addon.toolkit.roots) do
        if WowStubs.isVisible(root.frame) then n = n + 1 end
    end
    return n
end"""

_VISIBLE_TEXT = """function()
    local parts = {}
    for i = 1, #WowStubs.regions do
        local region = WowStubs.regions[i]
        if region.objectType == "FontString" and type(region.text) == "string"
            and region.text ~= "" and WowStubs.isVisible(region) then
            parts[#parts + 1] = region.text
        end
    end
    return table.concat(parts, "\\n")
end"""


def _globals(host: LuaHost) -> set[str]:
    return set(cast(list[str], host.to_python(host.function(_GLOBAL_NAMES)())))


def load_packaged(tmp_path: Path, version: LuaVersion) -> tuple[LuaHost, list[str]]:
    """Build the repo into a temp dist and load it in ``.toc`` order. Returns the host and the
    shared files that failed to load."""
    build = package_addon.collect()
    folder, _ = package_addon.write_dist(build, tmp_path / "dist")
    host = LuaHost(version, groups=())
    host.load_file(STUBS)
    broken: list[str] = []
    for relative in package_addon.read_toc_files(folder / config.TOC_FILE_NAME):
        path = folder.joinpath(*relative.parts)
        if relative.name in ADDON_FILES and len(relative.parts) == 1:
            host.load_file(path)  # the addon's own files must never fail
            continue
        try:
            host.load_file(path)
        except LuaHostError as exc:
            broken.append(f"{relative}: {exc}")
    return host, broken


@pytest.mark.parametrize("version", LUA_VERSIONS)
def test_packaged_addon_loads_and_shows_a_window_after_login(
    tmp_path: Path, version: LuaVersion
) -> None:
    host, _ = load_packaged(tmp_path, version)
    host.function(_LOGIN)()
    stubs: Any = host.function("function() return WowStubs end")()
    assert list(stubs.errors.values()) == [], "no Lua error reached the error handler"
    assert int(host.function(_VISIBLE_WINDOWS)(host.ns)) >= 1
    printed = "\n".join(str(line) for line in stubs.printed.values())
    assert "revision bundled-example-1" in printed
    text = str(host.function(_VISIBLE_TEXT)())
    assert "Gathering dashboard" in text or "Materials" in text


def test_addon_adds_no_globals_except_the_saved_variable_and_slash_commands(
    tmp_path: Path,
) -> None:
    build = package_addon.collect()
    folder, _ = package_addon.write_dist(build, tmp_path / "dist")
    host = LuaHost("5.1", groups=())
    host.load_file(STUBS)
    before = _globals(host)
    for relative in package_addon.read_toc_files(folder / config.TOC_FILE_NAME):
        try:
            host.load_file(folder.joinpath(*relative.parts))
        except LuaHostError:
            assert relative.name not in ADDON_FILES
    host.function(_LOGIN)()
    host.function(
        "function() SlashCmdList.FRAMECRAFT('status') SlashCmdList.FRAMECRAFT('reset') end"
    )()
    added = _globals(host) - before
    assert added == {"FrameCraftDB", "SLASH_FRAMECRAFT1", "SLASH_FRAMECRAFT2"}


def test_addon_constants_match_python_config() -> None:
    host = LuaHost("5.1", groups=())
    host.load_file(STUBS)
    host.load_file(config.ADDON_SRC_DIR / "bootstrap.lua")
    addon: Any = host.get("FrameCraft.Addon")
    assert addon.VERSION == config.ADDON_VERSION
    assert addon.SCHEMA_VERSION == config.GENERATED_SCHEMA_VERSION
    assert addon.limits.maxPanels == config.MAX_PANELS
    assert addon.limits.maxSourceBytes == config.MAX_SOURCE_BYTES
    assert addon.limits.maxTitleBytes == config.MAX_TITLE_CHARS * 4


def test_bundled_generated_lua_matches_the_contract() -> None:
    path = config.ADDON_SRC_DIR / config.GENERATED_FILE_NAME
    text = path.read_text(encoding="utf-8")
    assert text.startswith("-- Generated by FrameCraft Studio. Do not edit.\nlocal _, ns = ...\n")
    assert text.isascii() and "\r" not in text
    host = LuaHost("5.1", groups=())
    host.load_file(path)
    generated = cast(dict[str, Any], host.to_python(host.ns["generated"]))
    assert generated["schemaVersion"] == config.GENERATED_SCHEMA_VERSION
    assert generated["libraryVersion"] == config.LIBRARY_VERSION
    assert isinstance(generated["revision"], str) and generated["revision"]
    panels = cast(list[dict[str, Any]], generated["panels"])
    assert len(panels) == 1
    assert set(panels[0]) == {"id", "title", "source"}
    assert panels[0]["source"].startswith("root = Panel(")
    # Same id and source as `framecraft deploy-example gathering`, so position and ticks carry
    # over when Studio redeploys the example.
    assert panels[0]["id"] == "8d23053c-a085-52de-a0d2-46efdc4692b7"
    example = config.EXAMPLES_DIR / "gathering.oui"
    if example.is_file():
        assert panels[0]["source"] == example.read_text(encoding="utf-8")
    assert len(panels[0]["source"].encode("utf-8")) <= config.MAX_SOURCE_BYTES


def test_bundled_example_is_a_valid_program_for_the_shipped_runtime() -> None:
    try:
        host = LuaHost("5.1")
    except LuaHostError as exc:  # another workstream's file is mid-edit
        pytest.skip(f"shared Lua does not load right now: {exc}")
    if host.get("OpenUI.parse") is None or host.get("FrameCraft.isDeployable") is None:
        pytest.skip("the OpenUI runtime or the renderer core is not in the tree yet")
    host.load_file(config.ADDON_SRC_DIR / config.GENERATED_FILE_NAME)
    source = host.ns["generated"]["panels"][1]["source"]
    try:
        options = host.to_lua({})
        options["functions"] = host.ns["FrameCraft"]["Functions"]
        result = host.call("OpenUI.parse", source, host.ns["FrameCraftLibrary"], options)
    except LuaHostError as exc:
        pytest.skip(f"the OpenUI runtime cannot parse yet: {exc}")
    verdict: Any = host.call("FrameCraft.isDeployable", result)
    ok = cast(object, verdict[0] if isinstance(verdict, tuple) else verdict)
    assert ok is True, f"bundled example is not deployable: {verdict}"


_PROBE_SETUP = """function()
    -- A few classic-style getters, one returning a secret, one failing, plus API docs.
    GetNumSkillLines = function() return 2 end
    GetSkillLineInfo = function(i)
        if i == 1 then return "Professions", true end
        return "Herbalism", false, false, 150, 0, 0, 300
    end
    GetMoney = function() return WowStubs.secret() end
    GetNumFactions = function() error("boom") end
    APIDocumentation = { systems = {
        { Namespace = "C_Test", Functions = { { Name = "Get", Arguments = {
            { Name = "id", Type = "number" } },
            Returns = { { Name = "v", Type = "string", Nilable = true } } } },
          Events = { { LiteralName = "TEST_EVENT", Payload = {} } },
          Tables = { { Name = "Info", Type = "Structure",
            Fields = { { Name = "level", Type = "number" } } } } },
    } }
end"""


@pytest.mark.parametrize("version", LUA_VERSIONS)
def test_probe_records_the_client_api_without_touching_secrets(
    tmp_path: Path, version: LuaVersion
) -> None:
    host, _ = load_packaged(tmp_path, version)
    host.function(_LOGIN)()
    host.function(_PROBE_SETUP)()
    host.function("function() SlashCmdList.FRAMECRAFT('probe') end")()
    stubs: Any = host.function("function() return WowStubs end")()
    assert list(stubs.errors.values()) == []
    printed = "\n".join(str(line) for line in stubs.printed.values())
    assert "probe saved:" in printed and "1 documented functions" in printed
    probe: Any = host.function("function() return FrameCraftProbe end")()
    assert probe.version == 1
    assert list(probe.errors.values()) == []
    assert probe.found["GetSkillLineInfo"] == "function"
    assert "GetQuestLogTitle" in list(probe.missing.values())
    assert "PLAYER_MONEY" in list(probe.events.known.values())
    assert "TRADE_SKILL_UPDATE" in list(probe.events.unknown.values())
    herbalism = probe.samples["GetSkillLineInfo(2)"]
    assert herbalism[1] == "Herbalism" and herbalism[4] == 150 and herbalism[7] == 300
    assert probe.samples["GetMoney"][1] == "<secret>"
    assert "boom" in str(probe.samples["GetNumFactions"].error)
    assert probe.samples["GetWatchedFactionInfo"] == "<missing>"
    assert probe.samples["GetProfessions"][1] == 6
    assert list(probe.docs.functions.values()) == ["C_Test.Get(id:number) > v:string?"]
    assert list(probe.docs.events.values()) == ["TEST_EVENT()"]
    assert list(probe.docs.tables.values()) == ["C_Test.Info Structure {level:number}"]
    assert probe.events.method == "RegisterEvent"
    assert "GetSkillLineInfo" in list(probe.keywordGlobals.values())
