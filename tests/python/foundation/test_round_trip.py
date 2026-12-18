"""The whole chain no single workstream owns: Studio's deploy writer -> packaged addon ->
the game's load order (the built ``.toc``) on Lua 5.1 with WoW API stubs.

This is the closest thing to a ``/reload`` that can run outside the client.
"""

from __future__ import annotations

import sys
from pathlib import Path
from typing import Any

from framecraft import config
from framecraft.deployment import DeploymentService
from framecraft.luart import LuaHost
from framecraft.validate import validate_source

if str(config.REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(config.REPO_ROOT))

from scripts import package_addon  # noqa: E402

STUBS = config.REPO_ROOT / "tests" / "lua" / "addon" / "wow_stubs.lua"

_LOGIN = """function()
    WowStubs.fire("ADDON_LOADED", "FrameCraft")
    WowStubs.fire("PLAYER_LOGIN")
    WowStubs.fire("PLAYER_ENTERING_WORLD")
    WowStubs.advance(1)
end"""

_REPORT = """function(ns)
    local windows, texts = 0, {}
    for _, root in pairs(ns.FrameCraft.Addon.toolkit.roots) do
        if WowStubs.isVisible(root.frame) then windows = windows + 1 end
    end
    for i = 1, #WowStubs.regions do
        local region = WowStubs.regions[i]
        if region.objectType == "FontString" and type(region.text) == "string"
            and region.text ~= "" and WowStubs.isVisible(region) then
            texts[#texts + 1] = region.text
        end
    end
    local errors, printed = 0, {}
    for _ in pairs(WowStubs.errors) do errors = errors + 1 end
    for _, line in pairs(WowStubs.printed) do printed[#printed + 1] = tostring(line) end
    return windows, table.concat(texts, "\\n"), errors, table.concat(printed, "\\n")
end"""


def _install(tmp_path: Path) -> Path:
    """A fresh install of the packaged addon in a scratch AddOns folder."""
    target = tmp_path / "AddOns" / config.ADDON_NAME
    target.parent.mkdir(parents=True)
    package_addon.install(package_addon.collect(), target)
    return target


def _reload(addon_dir: Path) -> tuple[int, str, int, str]:
    """Load every file of the installed ``.toc`` in order, then log in."""
    host = LuaHost("5.1", groups=())
    host.load_file(STUBS)
    for relative in package_addon.read_toc_files(addon_dir / config.TOC_FILE_NAME):
        host.load_file(addon_dir.joinpath(*relative.parts))
    host.function(_LOGIN)()
    windows, texts, errors, printed = host.function(_REPORT)(host.ns)
    return int(windows), str(texts), int(errors), str(printed)


def test_deploy_then_reload_shows_every_enabled_panel(tmp_path: Path) -> None:
    addon_dir = _install(tmp_path)

    windows, texts, errors, printed = _reload(addon_dir)
    assert errors == 0
    assert windows == 1, "the bundled example shows right after install"
    assert "Gathering dashboard" in texts

    service = DeploymentService(tmp_path / "data", validator=validate_source)
    service.set_target(str(addon_dir))
    ids: dict[str, str] = {}
    for path in sorted(config.EXAMPLES_DIR.glob("*.oui")):
        panel: Any = service.create_panel(path.stem.title(), path.read_text(encoding="utf-8"))
        ids[path.stem] = str(panel["id"])
    first = service.deploy(config.LIBRARY_VERSION)
    assert first.panel_count == 4

    windows, texts, errors, printed = _reload(addon_dir)
    assert errors == 0
    assert windows == 4
    assert first.revision in printed
    for expected in (
        "Gathering dashboard",
        "Raid night",
        "Before the pull",
        "Values update",
        "Trade",
    ):
        assert expected in texts

    # Disable one panel and redeploy: the next reload shows exactly the enabled set.
    service.update_panel(ids["character"], enabled=False)
    second = service.deploy(config.LIBRARY_VERSION)
    assert second.revision != first.revision
    windows, texts, errors, printed = _reload(addon_dir)
    assert errors == 0
    assert windows == 3
    assert second.revision in printed
    assert "Values update" not in texts

    # Rollback republishes the previous set through the same writer.
    service.rollback()
    windows, texts, errors, _ = _reload(addon_dir)
    assert errors == 0
    assert windows == 4
    assert "Values update" in texts


def test_hostile_titles_and_text_stay_data_in_the_game_file(tmp_path: Path) -> None:
    addon_dir = _install(tmp_path)
    service = DeploymentService(tmp_path / "data", validator=validate_source)
    service.set_target(str(addon_dir))
    hostile = 'x"]] .. os.exit() --[[ |cffff0000red|r'
    escaped = hostile.replace("\\", "\\\\").replace('"', '\\"')
    source = f'root = Panel("Safe", [a])\na = Text("{escaped}")\n'
    service.create_panel("]] end ns.pwned = true --", source)
    service.deploy(config.LIBRARY_VERSION)

    host = LuaHost("5.1", groups=())
    host.load_file(addon_dir / config.GENERATED_FILE_NAME)
    assert host.ns["pwned"] is None
    generated: Any = host.to_python(host.ns["generated"])
    assert generated["panels"][0]["source"] == source

    windows, texts, errors, _ = _reload(addon_dir)
    assert errors == 0
    assert windows == 1
    assert "os.exit()" in texts, "the hostile text is displayed as text"
