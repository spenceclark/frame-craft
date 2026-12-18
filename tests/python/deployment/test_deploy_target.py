"""Deployment target checks: only a real, installed FrameCraft folder is accepted."""

from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path

import pytest
from deploy_testkit import (
    GOOD_SOURCE,
    ORIGINAL_GENERATED,
    FakeValidator,
    folder_listing,
    make_addon,
    make_service,
    toc_text,
)

from framecraft import config
from framecraft.deployment import (
    DeploymentService,
    NothingToRollBackError,
    TargetInvalidError,
    TargetNotConfiguredError,
    ValidationReportLike,
    check_target,
)


def _junction(link: Path, target: Path) -> None:
    """Create an NTFS junction (no admin rights needed) or skip the test."""
    if sys.platform != "win32":
        pytest.skip("junctions are a Windows feature")
    done = subprocess.run(
        ["cmd", "/c", "mklink", "/J", str(link), str(target)],
        capture_output=True,
        timeout=30,
        check=False,
    )
    if done.returncode != 0:
        pytest.skip("this machine cannot create junctions")


def _symlink(link: Path, target: Path, *, directory: bool = False) -> None:
    try:
        os.symlink(target, link, target_is_directory=directory)
    except OSError, NotImplementedError:
        pytest.skip("this machine cannot create symbolic links")


def test_valid_target(addon: Path) -> None:
    check = check_target(addon)
    assert check.valid is True
    assert check.path == addon
    assert check.generated_path == addon / config.GENERATED_FILE_NAME
    assert "schema 1" in check.message


def test_toc_without_library_field_is_accepted(tmp_path: Path) -> None:
    folder = make_addon(tmp_path, toc=toc_text(library=None))
    assert check_target(folder).valid is True


def test_toc_with_bom_and_crlf_is_read(tmp_path: Path) -> None:
    folder = make_addon(tmp_path)
    text = toc_text().replace("\n", "\r\n")
    (folder / config.TOC_FILE_NAME).write_bytes(b"\xef\xbb\xbf" + text.encode("utf-8"))
    assert check_target(folder).valid is True


def test_relative_and_empty_paths_are_rejected(
    addon: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.chdir(addon.parent)
    for bad in ("FrameCraft", "", ".", "bad\x00path"):
        check = check_target(bad)
        assert check.valid is False, bad
        assert check.generated_path is None


def test_dot_dot_is_rejected_even_when_it_leads_to_a_valid_folder(addon: Path) -> None:
    sneaky = addon / ".." / config.ADDON_NAME
    assert sneaky.resolve() == addon
    check = check_target(sneaky)
    assert check.valid is False
    assert ".." in check.message


def test_dot_dot_escape_to_another_addon_is_rejected(addon: Path) -> None:
    other = addon.parent / "OtherAddon"
    other.mkdir()
    (other / config.TOC_FILE_NAME).write_text(toc_text(), "utf-8")
    (other / config.GENERATED_FILE_NAME).write_bytes(b"-- other addon\n")
    assert check_target(addon / ".." / "OtherAddon").valid is False
    assert check_target(other).valid is False


def test_missing_folder(tmp_path: Path) -> None:
    check = check_target(tmp_path / "nowhere" / config.ADDON_NAME)
    assert check.valid is False
    assert "does not exist" in check.message


def test_a_file_is_not_a_folder(tmp_path: Path) -> None:
    path = tmp_path / config.ADDON_NAME
    path.write_bytes(b"not a folder")
    assert check_target(path).valid is False


def test_wrong_folder_name(tmp_path: Path) -> None:
    folder = make_addon(tmp_path, name="FrameCraftCopy")
    check = check_target(folder)
    assert check.valid is False
    assert config.ADDON_NAME in check.message
    assert check_target(folder.parent).valid is False


def test_missing_toc(addon: Path) -> None:
    (addon / config.TOC_FILE_NAME).unlink()
    check = check_target(addon)
    assert check.valid is False
    assert config.TOC_FILE_NAME in check.message


@pytest.mark.parametrize("schema", [None, "2", "0", "one", "1.0", "11", ""])
def test_wrong_or_missing_schema(tmp_path: Path, schema: str | None) -> None:
    folder = make_addon(tmp_path, toc=toc_text(schema=schema))
    check = check_target(folder)
    assert check.valid is False
    assert "schema" in check.message.lower()


def test_incompatible_library_in_manifest(tmp_path: Path) -> None:
    folder = make_addon(tmp_path, toc=toc_text(library="1.0.0"))
    check = check_target(folder)
    assert check.valid is False
    assert "1.0.0" in check.message


def test_schema_only_in_a_comment_does_not_count(tmp_path: Path) -> None:
    toc = toc_text(schema=None) + "# ## X-FrameCraft-Schema: 1\nX-FrameCraft-Schema: 1\n"
    assert check_target(make_addon(tmp_path, toc=toc)).valid is False


def test_generated_missing(addon: Path) -> None:
    (addon / config.GENERATED_FILE_NAME).unlink()
    check = check_target(addon)
    assert check.valid is False
    assert config.GENERATED_FILE_NAME in check.message


def test_generated_is_a_directory(addon: Path) -> None:
    (addon / config.GENERATED_FILE_NAME).unlink()
    (addon / config.GENERATED_FILE_NAME).mkdir()
    check = check_target(addon)
    assert check.valid is False
    assert "regular file" in check.message


def test_generated_symlink_to_a_file_outside_is_rejected(addon: Path, tmp_path: Path) -> None:
    outside = tmp_path / "outside.lua"
    outside.write_bytes(b"-- precious\n")
    generated = addon / config.GENERATED_FILE_NAME
    generated.unlink()
    _symlink(generated, outside)
    check = check_target(addon)
    assert check.valid is False
    assert "symbolic link" in check.message
    assert outside.read_bytes() == b"-- precious\n"


def test_toc_symlink_is_rejected(addon: Path, tmp_path: Path) -> None:
    outside = tmp_path / "elsewhere.toc"
    outside.write_text(toc_text(), "utf-8")
    toc = addon / config.TOC_FILE_NAME
    toc.unlink()
    _symlink(toc, outside)
    assert check_target(addon).valid is False


def test_folder_symlink_is_rejected(tmp_path: Path) -> None:
    real = make_addon(tmp_path / "real")
    links = tmp_path / "links"
    links.mkdir()
    link = links / config.ADDON_NAME
    _symlink(link, real, directory=True)
    check = check_target(link)
    assert check.valid is False
    assert "symbolic link or junction" in check.message


def test_folder_junction_is_rejected(tmp_path: Path) -> None:
    real = make_addon(tmp_path / "real")
    links = tmp_path / "links"
    links.mkdir()
    link = links / config.ADDON_NAME
    _junction(link, real)
    try:
        check = check_target(link)
        assert check.valid is False
        assert "symbolic link or junction" in check.message
    finally:
        os.rmdir(link)
    assert folder_listing(real)[config.GENERATED_FILE_NAME] == ORIGINAL_GENERATED


# -- the service's target configuration ---------------------------------------------------------


def test_no_target_means_no_deployment(data_dir: Path) -> None:
    svc = make_service(data_dir)
    assert svc.status().target is None
    svc.create_panel("Gathering", GOOD_SOURCE)
    with pytest.raises(TargetNotConfiguredError):
        svc.deploy(config.LIBRARY_VERSION)


def test_set_target_stores_only_valid_folders(data_dir: Path, addon: Path, tmp_path: Path) -> None:
    svc = make_service(data_dir)
    wrong = make_addon(tmp_path / "wrong", name="NotFrameCraft")
    with pytest.raises(TargetInvalidError):
        svc.set_target(wrong)
    assert svc.status().target is None
    status = svc.set_target(addon)
    assert status.target is not None
    assert (status.target.path, status.target.valid) == (str(addon), True)
    with pytest.raises(TargetInvalidError):
        svc.set_target(wrong)
    assert svc.configured_target() == addon
    # A second service on the same data dir sees the stored target.
    assert make_service(data_dir).configured_target() == addon


def test_default_target_is_only_a_candidate_until_it_is_confirmed(
    data_dir: Path, addon: Path, tmp_path: Path
) -> None:
    svc = make_service(data_dir, default_target=addon)
    svc.create_panel("Gathering", GOOD_SOURCE)
    status = svc.status()
    assert status.target is not None
    assert (status.target.path, status.target.valid) == (str(addon), False)
    assert "Confirm" in status.target.message
    assert svc.configured_target() is None and svc.candidate_target() == addon
    # Nothing is ever written into a folder nobody confirmed.
    with pytest.raises(TargetNotConfiguredError) as caught:
        svc.deploy(config.LIBRARY_VERSION)
    assert caught.value.details == {"candidate": str(addon)}
    with pytest.raises(NothingToRollBackError):
        svc.rollback()
    assert folder_listing(addon)[config.GENERATED_FILE_NAME] == ORIGINAL_GENERATED

    svc.set_target(addon)
    confirmed = svc.status().target
    assert confirmed is not None and confirmed.valid is True
    svc.deploy(config.LIBRARY_VERSION)
    assert folder_listing(addon)[config.GENERATED_FILE_NAME] != ORIGINAL_GENERATED

    other = make_addon(tmp_path / "second")
    svc.set_target(other)
    assert svc.configured_target() == other


def test_unusable_default_candidate_is_explained(data_dir: Path, tmp_path: Path) -> None:
    svc = make_service(data_dir, default_target=tmp_path / "missing" / config.ADDON_NAME)
    target = svc.status().target
    assert target is not None and target.valid is False
    assert "does not exist" in target.message


def test_target_that_became_invalid_blocks_deploy_and_shows_in_status(
    service: DeploymentService, addon: Path
) -> None:
    service.create_panel("Gathering", GOOD_SOURCE)
    (addon / config.TOC_FILE_NAME).write_text(toc_text(schema="2"), "utf-8")
    status = service.status()
    assert status.target is not None and status.target.valid is False
    before = folder_listing(addon)
    with pytest.raises(TargetInvalidError):
        service.deploy(config.LIBRARY_VERSION)
    assert folder_listing(addon) == before


def test_target_swapped_while_validating_is_caught_before_writing(
    data_dir: Path, addon: Path
) -> None:
    """The folder is checked again after validation, right before the write."""
    generated = addon / config.GENERATED_FILE_NAME

    class SwappingValidator(FakeValidator):
        def __call__(self, source: str) -> ValidationReportLike:
            generated.unlink()
            generated.mkdir()
            return super().__call__(source)

    svc = make_service(data_dir, validator=FakeValidator())
    svc.set_target(addon)
    svc.create_panel("Gathering", GOOD_SOURCE)
    swapping = make_service(data_dir, validator=SwappingValidator())
    with pytest.raises(TargetInvalidError):
        swapping.deploy(config.LIBRARY_VERSION)
    assert generated.is_dir()
    assert swapping.status().deployed_revision is None


def test_corrupt_target_file_falls_back_to_the_default(data_dir: Path, addon: Path) -> None:
    svc = make_service(data_dir, default_target=None)
    svc.set_target(addon)
    (data_dir / "target.json").write_bytes(b"\x00\x01 not json")
    assert svc.configured_target() is None
    assert any(p.name.startswith("target.json.corrupt-") for p in data_dir.iterdir())
