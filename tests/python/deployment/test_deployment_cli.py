"""The ``framecraft`` command line: the no-key, no-browser installation test path."""

from __future__ import annotations

import importlib.util
from pathlib import Path

import pytest
import uvicorn
from deploy_testkit import (
    BAD_MARKER,
    GOOD_SOURCE,
    ORIGINAL_GENERATED,
    OTHER_SOURCE,
    FakeValidator,
    load_generated,
    loaded_panels,
    make_addon,
    make_service,
)

from framecraft import cli, config
from framecraft.deployment import DeploymentService
from framecraft.panels import example_panel_id


@pytest.fixture
def examples(tmp_path: Path) -> Path:
    folder = tmp_path / "examples"
    folder.mkdir()
    (folder / "gathering.oui").write_text(GOOD_SOURCE, "utf-8", newline="\n")
    (folder / "check-list.oui").write_text(OTHER_SOURCE, "utf-8", newline="\n")
    (folder / "broken.oui").write_text(f"root = Nope({BAD_MARKER})\n", "utf-8", newline="\n")
    return folder


@pytest.fixture
def wired(
    data_dir: Path, validator: FakeValidator, monkeypatch: pytest.MonkeyPatch
) -> DeploymentService:
    """Route the CLI to a service on temporary paths with the fake validator."""
    svc = make_service(data_dir, validator=validator)

    def fixed_service(data_dir: Path | None = None) -> DeploymentService:
        return svc

    monkeypatch.setattr(cli, "build_service", fixed_service)
    monkeypatch.setattr(cli, "load_validator", lambda: validator)
    return svc


def _generated(addon: Path) -> Path:
    return addon / config.GENERATED_FILE_NAME


def test_status_and_target(
    wired: DeploymentService, addon: Path, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    assert cli.main(["status"]) == 0
    assert "not configured" in capsys.readouterr().out
    assert cli.main(["target"]) == 1
    capsys.readouterr()

    wrong = make_addon(tmp_path / "wrong", name="Elsewhere")
    assert cli.main(["target", str(wrong)]) == 1
    assert "error:" in capsys.readouterr().err
    assert wired.configured_target() is None

    assert cli.main(["target", str(addon)]) == 0
    assert str(addon) in capsys.readouterr().out
    assert wired.configured_target() == addon
    assert cli.main(["target"]) == 0
    assert cli.main(["status"]) == 0
    out = capsys.readouterr().out
    assert "nothing deployed" in out and "0 saved" in out
    assert _generated(addon).read_bytes() == ORIGINAL_GENERATED


def test_deploy_example_then_rollback(
    wired: DeploymentService, addon: Path, examples: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    assert cli.main(["target", str(addon)]) == 0
    assert cli.main(["deploy-example", "gathering", "--examples-dir", str(examples)]) == 0
    out = capsys.readouterr().out
    assert "Written. Type /reload in WoW." in out
    assert str(_generated(addon)) in out
    assert "loaded" not in out.lower().replace("/reload", "")
    panels = loaded_panels(_generated(addon).read_text("ascii"))
    assert panels == [
        {"id": example_panel_id("gathering"), "title": "Gathering", "source": GOOD_SOURCE}
    ]

    # Deploying the same example again keeps its id; a second example joins the set.
    assert cli.main(["deploy-example", "gathering", "--examples-dir", str(examples)]) == 0
    assert (
        cli.main(
            ["deploy-example", "check-list", "--examples-dir", str(examples), "--title", "To do"]
        )
        == 0
    )
    panels = loaded_panels(_generated(addon).read_text("ascii"))
    assert [(p["id"], p["title"]) for p in panels] == [
        (example_panel_id("gathering"), "Gathering"),
        (example_panel_id("check-list"), "To do"),
    ]
    assert len(wired.list_panels()) == 2
    capsys.readouterr()

    assert cli.main(["rollback"]) == 0
    assert "Written. Type /reload in WoW." in capsys.readouterr().out
    panels = loaded_panels(_generated(addon).read_text("ascii"))
    assert [p["id"] for p in panels] == [example_panel_id("gathering")]

    assert cli.main(["deploy"]) == 0
    assert len(loaded_panels(_generated(addon).read_text("ascii"))) == 2
    assert cli.main(["status"]) == 0
    out = capsys.readouterr().out
    revision = load_generated(_generated(addon).read_text("ascii"))["revision"]
    assert isinstance(revision, str) and revision in out
    assert "2 saved, 2 enabled" in out


def test_deploy_example_refusals(
    wired: DeploymentService, addon: Path, examples: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    assert cli.main(["deploy-example", "gathering", "--examples-dir", str(examples)]) == 1
    assert "No addon folder is configured" in capsys.readouterr().err
    assert wired.list_panels() == []
    assert cli.main(["target", str(addon)]) == 0
    capsys.readouterr()

    assert cli.main(["deploy-example", "missing", "--examples-dir", str(examples)]) == 2
    err = capsys.readouterr().err
    assert "broken, check-list, gathering" in err
    for bad in ("../gathering", "gathering.oui", "a/b", ""):
        assert cli.main(["deploy-example", bad, "--examples-dir", str(examples)]) == 2
    capsys.readouterr()

    assert cli.main(["deploy-example", "broken", "--examples-dir", str(examples)]) == 1
    err = capsys.readouterr().err
    assert "unknown-component" in err and "unresolved names: missing" in err
    assert wired.list_panels() == []
    assert _generated(addon).read_bytes() == ORIGINAL_GENERATED


def test_rollback_and_deploy_errors_have_exit_codes(
    wired: DeploymentService,
    addon: Path,
    validator: FakeValidator,
    capsys: pytest.CaptureFixture[str],
) -> None:
    assert cli.main(["target", str(addon)]) == 0
    assert cli.main(["rollback"]) == 1
    assert "no earlier deployment" in capsys.readouterr().err

    wired.create_panel("Gathering", GOOD_SOURCE)
    wired.panels.create("Broken", f"root = Nope({BAD_MARKER})")
    assert cli.main(["deploy"]) == 1
    err = capsys.readouterr().err
    assert "'Broken'" in err and "1:8: error unknown-component" in err

    validator.unavailable = RuntimeError("no Lua runtime")
    assert cli.main(["deploy"]) == 2
    assert "no Lua runtime" in capsys.readouterr().err
    assert _generated(addon).read_bytes() == ORIGINAL_GENERATED


def test_validate_command(
    wired: DeploymentService,
    examples: Path,
    validator: FakeValidator,
    tmp_path: Path,
    capsys: pytest.CaptureFixture[str],
) -> None:
    assert cli.main(["validate", str(examples / "gathering.oui")]) == 0
    assert "valid (3 nodes)" in capsys.readouterr().out
    assert cli.main(["validate", str(examples / "broken.oui")]) == 1
    out = capsys.readouterr().out
    assert "broken.oui: invalid" in out and "1:8: error unknown-component" in out
    assert cli.main(["validate", str(tmp_path / "nope.oui")]) == 2
    big = tmp_path / "big.oui"
    big.write_bytes(b"a" * (config.MAX_SOURCE_BYTES + 1))
    assert cli.main(["validate", str(big)]) == 2
    binary = tmp_path / "binary.oui"
    binary.write_bytes(b"\xff\xfe\x00")
    assert cli.main(["validate", str(binary)]) == 2
    validator.unavailable = TimeoutError("validation timed out")
    assert cli.main(["validate", str(examples / "gathering.oui")]) == 2
    assert "not available" in capsys.readouterr().err


def test_serve_starts_uvicorn_on_loopback_with_the_app_factory(
    monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    started: list[tuple[str, dict[str, object]]] = []

    def fake_run(app: str, **options: object) -> None:
        started.append((app, options))

    monkeypatch.setattr(uvicorn, "run", fake_run)

    def found(name: str) -> object:
        return object()

    monkeypatch.setattr(importlib.util, "find_spec", found)
    assert cli.main(["serve"]) == 0
    assert started == [
        (
            "framecraft.api:create_app",
            {"factory": True, "host": config.DEFAULT_HOST, "port": config.DEFAULT_PORT},
        )
    ]
    assert capsys.readouterr().err == ""
    assert cli.main(["serve", "--host", "0.0.0.0", "--port", "9000"]) == 0
    assert started[-1][1] == {"factory": True, "host": "0.0.0.0", "port": 9000}
    assert "not a loopback address" in capsys.readouterr().err


def test_serve_without_the_api_module_fails_cleanly(
    monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    def never(app: str, **options: object) -> None:
        raise AssertionError("uvicorn must not start")

    monkeypatch.setattr(uvicorn, "run", never)

    def missing(name: str) -> None:
        return None

    monkeypatch.setattr(importlib.util, "find_spec", missing)
    assert cli.main(["serve"]) == 2
    assert "framecraft.api" in capsys.readouterr().err


def test_usage_errors_exit_with_2() -> None:
    for argv in ([], ["nonsense"], ["deploy-example"], ["serve", "--port", "x"]):
        with pytest.raises(SystemExit) as caught:
            cli.main(argv)
        assert caught.value.code == 2


def test_default_service_uses_the_configured_directories(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    svc = cli.build_service()
    assert svc.data_dir == (tmp_path / "env-data").resolve()
    assert svc.configured_target() is None
    assert svc.candidate_target() == tmp_path / "env-addon" / config.ADDON_NAME
    explicit = cli.build_service(tmp_path / "other-data")
    assert explicit.data_dir == tmp_path / "other-data"

    seen: list[Path | None] = []

    def recording(data_dir: Path | None = None) -> DeploymentService:
        seen.append(data_dir)
        return make_service(tmp_path / "cli-data")

    monkeypatch.setattr(cli, "build_service", recording)
    assert cli.main(["--data-dir", str(tmp_path / "cli-data"), "status"]) == 0
    assert cli.main(["status"]) == 0
    assert seen == [tmp_path / "cli-data", None]


def test_console_output_never_fails_on_unencodable_text(
    wired: DeploymentService, addon: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    assert cli.main(["target", str(addon)]) == 0
    wired.create_panel("\U0001f525 fire \u4e2d\u6587", GOOD_SOURCE)
    assert cli.main(["deploy"]) == 0
    assert cli.main(["status"]) == 0
    assert "1 saved, 1 enabled" in capsys.readouterr().out


def test_default_folder_is_offered_but_not_used_until_confirmed(
    data_dir: Path,
    addon: Path,
    examples: Path,
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
) -> None:
    svc = make_service(data_dir, default_target=addon)

    def fixed_service(data_dir: Path | None = None) -> DeploymentService:
        return svc

    monkeypatch.setattr(cli, "build_service", fixed_service)
    assert cli.main(["target"]) == 1
    assert f'framecraft target "{addon}"' in capsys.readouterr().out
    assert cli.main(["deploy-example", "gathering", "--examples-dir", str(examples)]) == 1
    assert cli.main(["deploy"]) == 1
    assert _generated(addon).read_bytes() == ORIGINAL_GENERATED
    assert cli.main(["status"]) == 0
    assert "not ready: A FrameCraft addon folder was found here" in capsys.readouterr().out

    assert cli.main(["target", str(addon)]) == 0
    assert cli.main(["deploy-example", "gathering", "--examples-dir", str(examples)]) == 0
    assert _generated(addon).read_bytes() != ORIGINAL_GENERATED
