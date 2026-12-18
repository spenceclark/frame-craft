"""scripts/package_addon.py: build layout, deterministic output and the install rules.

Every test works on temporary directories. Nothing here touches the real game folder.
"""

from __future__ import annotations

import zipfile
from pathlib import Path, PurePosixPath

import pytest
from scripts import package_addon

from framecraft import config, deployment

GENERATED_EXAMPLE = '-- example\nlocal _, ns = ...\nns.generated = { revision = "bundled" }\n'


def _write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(text.encode("utf-8"))


def make_sources(root: Path) -> package_addon.SourceLayout:
    """A small source tree shaped like the repo."""
    _write(root / "lua/openui/files.txt", "# order\ninit.lua\nsub/lexer.lua  # nested\n\n")
    _write(root / "lua/openui/init.lua", "local _, ns = ...\nns.OpenUI = {}\n")
    _write(root / "lua/openui/sub/lexer.lua", "local _, ns = ...\nns.OpenUI.Lexer = {}\n")
    _write(root / "lua/openui/not_listed.lua", "error('never shipped')\n")
    _write(root / "lua/generated/Library.lua", "local _, ns = ...\nns.FrameCraftLibrary = {}\n")
    _write(root / "lua/framecraft/files.txt", "init.lua\n")
    _write(root / "lua/framecraft/init.lua", "local _, ns = ...\nns.FrameCraft = {}\n")
    _write(root / "addon/FrameCraft/files.txt", "bootstrap.lua\nGenerated.lua\nMain.lua\n")
    _write(root / "addon/FrameCraft/bootstrap.lua", "local _, ns = ...\n")
    _write(root / "addon/FrameCraft/Generated.lua", GENERATED_EXAMPLE)
    _write(root / "addon/FrameCraft/Main.lua", "local _, ns = ...\n")
    return package_addon.SourceLayout.from_repo(root)


def names(build: package_addon.Build) -> list[str]:
    return [item.relative.as_posix() for item in build.lua_files]


def tree(folder: Path) -> dict[str, bytes]:
    return {
        path.relative_to(folder).as_posix(): path.read_bytes()
        for path in sorted(folder.rglob("*"))
        if path.is_file()
    }


def addons_target(tmp_path: Path) -> Path:
    addons = tmp_path / "game" / "Interface" / "AddOns"
    addons.mkdir(parents=True)
    return addons / "FrameCraft"


# -- collecting and the .toc ----------------------------------------------------------------


def test_load_order_is_openui_library_renderer_addon(tmp_path: Path) -> None:
    build = package_addon.collect(make_sources(tmp_path))
    assert names(build) == [
        "openui/init.lua",
        "openui/sub/lexer.lua",
        "Library.lua",
        "framecraft/init.lua",
        "bootstrap.lua",
        "Generated.lua",
        "Main.lua",
    ]
    assert build.warnings == ()
    assert build.version == config.ADDON_VERSION


def test_toc_has_the_contract_fields_and_backslash_paths(tmp_path: Path) -> None:
    build = package_addon.collect(make_sources(tmp_path))
    assert build.toc == (
        f"## Interface: {config.INTERFACE_VERSION}\n"
        "## Title: FrameCraft\n"
        f"## Notes: {package_addon.ADDON_NOTES}\n"
        f"## Version: {config.ADDON_VERSION}\n"
        "## SavedVariables: FrameCraftDB, FrameCraftProbe\n"
        f"## X-FrameCraft-Schema: {config.GENERATED_SCHEMA_VERSION}\n"
        f"## X-FrameCraft-Library: {config.LIBRARY_VERSION}\n"
        "\n"
        "openui\\init.lua\n"
        "openui\\sub\\lexer.lua\n"
        "Library.lua\n"
        "framecraft\\init.lua\n"
        "bootstrap.lua\n"
        "Generated.lua\n"
        "Main.lua\n"
    )
    assert "## Interface: 16001\n" in build.toc
    lines = build.toc.splitlines()
    assert lines.index("Generated.lua") < lines.index("Main.lua")


def test_missing_or_empty_shared_lists_are_tolerated(tmp_path: Path) -> None:
    layout = make_sources(tmp_path)
    (tmp_path / "lua/openui/files.txt").unlink()
    _write(tmp_path / "lua/framecraft/files.txt", "# nothing yet\n")
    (tmp_path / "lua/generated/Library.lua").unlink()
    build = package_addon.collect(layout)
    assert names(build) == ["bootstrap.lua", "Generated.lua", "Main.lua"]
    assert len(build.warnings) == 3


def test_a_listed_shared_file_that_is_not_written_yet_is_left_out(tmp_path: Path) -> None:
    layout = make_sources(tmp_path)
    _write(tmp_path / "lua/framecraft/files.txt", "init.lua\nview.lua\n")
    build = package_addon.collect(layout)
    assert "framecraft/view.lua" not in names(build)
    assert "framecraft\\view.lua" not in build.toc
    assert any("view.lua" in warning for warning in build.warnings)


@pytest.mark.parametrize(
    ("listing", "message"),
    [
        ("bootstrap.lua\nMain.lua\nGenerated.lua\n", "must come before"),
        ("bootstrap.lua\nGenerated.lua\n", "must list Main.lua"),
        ("bootstrap.lua\nMain.lua\n", "must list Generated.lua"),
        ("Generated.lua\nMain.lua\nmissing.lua\n", "does not exist"),
        ("Generated.lua\nMain.lua\n../escape.lua\n", "not a relative .lua file name"),
        ("Generated.lua\nMain.lua\n/abs.lua\n", "not a relative .lua file name"),
        ("Generated.lua\nMain.lua\nC:\\abs.lua\n", "not a relative .lua file name"),
        ("Generated.lua\nMain.lua\nnotes.txt\n", "not a relative .lua file name"),
        ("Generated.lua\nMain.lua\nmain.lua\n", "listed twice"),
        ("Generated.lua\nMain.lua\nopenui/extra.lua\n", "collides"),
        ("Generated.lua\nMain.lua\nLibrary.lua\n", "collides"),
    ],
)
def test_invalid_addon_lists_fail_the_build(tmp_path: Path, listing: str, message: str) -> None:
    layout = make_sources(tmp_path)
    _write(tmp_path / "addon/FrameCraft/files.txt", listing)
    with pytest.raises(package_addon.BuildError, match=message):
        package_addon.collect(layout)


def test_text_is_normalised_to_utf8_without_bom_and_lf(tmp_path: Path) -> None:
    layout = make_sources(tmp_path)
    (tmp_path / "addon/FrameCraft/Main.lua").write_bytes(
        b"\xef\xbb\xbflocal _, ns = ...\r\n-- caf\xc3\xa9\r\nreturn\r"
    )
    build = package_addon.collect(layout)
    main = next(item for item in build.lua_files if item.relative.name == "Main.lua")
    assert main.data == b"local _, ns = ...\n-- caf\xc3\xa9\nreturn\n"
    (tmp_path / "addon/FrameCraft/Main.lua").write_bytes(b"\xff\xfe not utf-8")
    with pytest.raises(package_addon.BuildError, match="not valid UTF-8"):
        package_addon.collect(layout)


# -- dist -----------------------------------------------------------------------------------


def test_write_dist_writes_the_folder_and_the_zip(tmp_path: Path) -> None:
    build = package_addon.collect(make_sources(tmp_path / "src"))
    folder, archive = package_addon.write_dist(build, tmp_path / "dist")
    assert folder == tmp_path / "dist" / "FrameCraft"
    assert archive == tmp_path / "dist" / f"FrameCraft-{config.ADDON_VERSION}.zip"
    on_disk = tree(folder)
    assert sorted(on_disk) == sorted([*names(build), "FrameCraft.toc"])
    assert on_disk["FrameCraft.toc"] == build.toc.encode("utf-8")
    assert on_disk["Generated.lua"] == GENERATED_EXAMPLE.encode("utf-8")
    assert all(b"\r" not in data for data in on_disk.values())
    with zipfile.ZipFile(archive) as zf:
        assert sorted(zf.namelist()) == sorted(f"FrameCraft/{name}" for name in on_disk)
        assert zf.read("FrameCraft/FrameCraft.toc") == build.toc.encode("utf-8")
        assert zf.testzip() is None


def test_output_is_deterministic(tmp_path: Path) -> None:
    layout = make_sources(tmp_path / "src")
    first = package_addon.write_dist(package_addon.collect(layout), tmp_path / "one")
    second = package_addon.write_dist(package_addon.collect(layout), tmp_path / "two")
    assert first[1].read_bytes() == second[1].read_bytes()
    assert tree(first[0]) == tree(second[0])


def test_rebuilding_removes_files_that_left_the_build(tmp_path: Path) -> None:
    layout = make_sources(tmp_path / "src")
    dist = tmp_path / "dist"
    package_addon.write_dist(package_addon.collect(layout), dist)
    _write(tmp_path / "src/lua/openui/files.txt", "init.lua\n")
    folder, _ = package_addon.write_dist(package_addon.collect(layout), dist)
    assert not (folder / "openui" / "sub" / "lexer.lua").exists()


# -- install --------------------------------------------------------------------------------


def test_first_install_copies_everything_including_the_example(tmp_path: Path) -> None:
    build = package_addon.collect(make_sources(tmp_path / "src"))
    target = addons_target(tmp_path)
    report = package_addon.install(build, target)
    assert report.target == target
    assert report.generated_kept is False
    assert report.removed == ()
    assert sorted(report.written) == sorted([*names(build), "FrameCraft.toc"])
    assert tree(target) == {item.relative.as_posix(): item.data for item in build.files}


def test_reinstall_never_overwrites_generated_lua(tmp_path: Path) -> None:
    layout = make_sources(tmp_path / "src")
    target = addons_target(tmp_path)
    package_addon.install(package_addon.collect(layout), target)
    deployed = b'-- deployed by Studio\nlocal _, ns = ...\nns.generated = { revision = "live" }\n'
    (target / "Generated.lua").write_bytes(deployed)
    (target / "Generated.lua.tmp").write_bytes(b"deployment temp file")
    (target / "notes.txt").write_bytes(b"not ours")

    _write(tmp_path / "src/addon/FrameCraft/Main.lua", "local _, ns = ...\n-- v2\n")
    _write(tmp_path / "src/addon/FrameCraft/Generated.lua", "-- a newer bundled example\n")
    report = package_addon.install(package_addon.collect(layout), target)

    assert report.generated_kept is True
    assert (target / "Generated.lua").read_bytes() == deployed
    assert "Generated.lua" not in report.written
    assert report.written == ("Main.lua",)
    assert (target / "Main.lua").read_bytes() == b"local _, ns = ...\n-- v2\n"
    assert (target / "Generated.lua.tmp").read_bytes() == b"deployment temp file"
    assert (target / "notes.txt").read_bytes() == b"not ours"


def test_reinstall_removes_runtime_files_that_left_the_build(tmp_path: Path) -> None:
    layout = make_sources(tmp_path / "src")
    target = addons_target(tmp_path)
    _write(
        tmp_path / "src/addon/FrameCraft/files.txt",
        "bootstrap.lua\nold.lua\nGenerated.lua\nMain.lua\n",
    )
    _write(tmp_path / "src/addon/FrameCraft/old.lua", "-- old\n")
    package_addon.install(package_addon.collect(layout), target)
    _write(target / "openui" / "stray.lua", "-- left by an older build\n")
    _write(target / "keep" / "mine.lua", "-- not a runtime folder\n")

    _write(tmp_path / "src/addon/FrameCraft/files.txt", "bootstrap.lua\nGenerated.lua\nMain.lua\n")
    _write(tmp_path / "src/lua/openui/files.txt", "init.lua\n")
    report = package_addon.install(package_addon.collect(layout), target)

    assert sorted(report.removed) == ["old.lua", "openui/stray.lua", "openui/sub/lexer.lua"]
    assert not (target / "old.lua").exists()
    assert not (target / "openui" / "sub").exists()
    assert (target / "keep" / "mine.lua").exists()
    assert (target / "Generated.lua").exists()
    installed = package_addon.read_toc_files(target / "FrameCraft.toc")
    assert PurePosixPath("old.lua") not in installed
    assert all((target / path).is_file() for path in installed)


def test_install_is_idempotent(tmp_path: Path) -> None:
    build = package_addon.collect(make_sources(tmp_path / "src"))
    target = addons_target(tmp_path)
    package_addon.install(build, target)
    before = tree(target)
    report = package_addon.install(build, target)
    assert report.written == ()
    assert report.removed == ()
    assert report.generated_kept is True
    assert len(report.unchanged) == len(build.files) - 1
    assert tree(target) == before
    assert not list(target.rglob("*.fc-install-tmp"))


def test_install_refuses_targets_that_are_not_a_framecraft_folder(tmp_path: Path) -> None:
    build = package_addon.collect(make_sources(tmp_path / "src"))
    addons = addons_target(tmp_path).parent

    with pytest.raises(package_addon.InstallError, match="named FrameCraft"):
        package_addon.install(build, addons / "SomeOtherAddon")
    with pytest.raises(package_addon.InstallError, match="does not exist"):
        package_addon.install(build, tmp_path / "nowhere" / "FrameCraft")

    foreign = tmp_path / "foreign" / "FrameCraft"
    _write(foreign / "FrameCraft.toc", "## Interface: 16001\n## Title: Somebody else\nCore.lua\n")
    _write(foreign / "Core.lua", "-- theirs\n")
    with pytest.raises(package_addon.InstallError, match="not a FrameCraft install"):
        package_addon.install(build, foreign)
    assert tree(foreign)["Core.lua"] == b"-- theirs\n"

    no_toc = tmp_path / "plain" / "FrameCraft"
    _write(no_toc / "something.txt", "x")
    with pytest.raises(package_addon.InstallError, match="not a FrameCraft install"):
        package_addon.install(build, no_toc)

    as_file = tmp_path / "file" / "FrameCraft"
    _write(as_file, "a file, not a folder")
    with pytest.raises(package_addon.InstallError, match="not a plain folder"):
        package_addon.install(build, as_file)
    assert not (addons / "SomeOtherAddon").exists()


def test_install_into_an_existing_empty_folder_is_allowed(tmp_path: Path) -> None:
    build = package_addon.collect(make_sources(tmp_path / "src"))
    target = addons_target(tmp_path)
    target.mkdir()
    report = package_addon.install(build, target)
    assert "Generated.lua" in report.written


def test_read_toc_files_ignores_headers_and_unsafe_paths(tmp_path: Path) -> None:
    toc = tmp_path / "FrameCraft.toc"
    _write(
        toc,
        "## Interface: 16001\n# comment\n\nopenui\\init.lua\n..\\evil.lua\nC:\\x.lua\nMain.lua\n",
    )
    assert package_addon.read_toc_files(toc) == [
        PurePosixPath("openui/init.lua"),
        PurePosixPath("Main.lua"),
    ]


# -- the real repository and the command line -------------------------------------------------


def test_repo_build_is_valid() -> None:
    build = package_addon.collect()
    listed = names(build)
    assert listed.index("Generated.lua") < listed.index("Main.lua")
    assert listed[-1] == "Main.lua"
    assert "bootstrap.lua" in listed
    assert not any(name.startswith("testing/") for name in listed)
    shared = [name for name in listed if "/" in name or name == "Library.lua"]
    assert listed[: len(shared)] == shared, "shared Lua loads before the addon files"
    assert all(b"\r" not in item.data for item in build.files)


def test_command_line_builds_and_installs_to_an_explicit_target(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    target = addons_target(tmp_path)
    dist = tmp_path / "dist"
    code = package_addon.main(["--dist", str(dist), "--install", "--target", str(target)])
    out = capsys.readouterr().out
    assert code == 0
    assert (dist / "FrameCraft" / "FrameCraft.toc").is_file()
    assert (dist / f"FrameCraft-{config.ADDON_VERSION}.zip").is_file()
    assert (target / "FrameCraft.toc").is_file()
    assert (target / "Generated.lua").is_file()
    assert "installed to" in out

    assert package_addon.main(["--dist", str(dist), "--install", "--target", str(target)]) == 0
    assert "kept the existing Generated.lua" in capsys.readouterr().out


def test_an_installed_folder_is_a_valid_deploy_target_for_studio(tmp_path: Path) -> None:
    """The consumer side: Studio's own target check must accept what the script installs."""
    target = addons_target(tmp_path)
    package_addon.install(package_addon.collect(), target)
    verdict = deployment.check_target(target)
    assert verdict.valid, verdict.message


def test_command_line_reports_a_bad_target(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    code = package_addon.main(
        ["--dist", str(tmp_path / "dist"), "--install", "--target", str(tmp_path / "Wrong")]
    )
    assert code == 1
    assert "install failed" in capsys.readouterr().err
    with pytest.raises(SystemExit):
        package_addon.main(["--target", str(tmp_path / "FrameCraft")])
