"""Fixtures for the deployment tests. Every path is under pytest's ``tmp_path``."""

from __future__ import annotations

from pathlib import Path

import pytest
from deploy_testkit import FakeValidator, make_addon, make_service

from framecraft import config
from framecraft.deployment import DeploymentService


@pytest.fixture(autouse=True)
def isolated_environment(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    """Point the data dir and the default addon dir away from the real ones, always."""
    monkeypatch.setenv(config.ENV_DATA_DIR, str(tmp_path / "env-data"))
    monkeypatch.setenv(config.ENV_ADDON_DIR, str(tmp_path / "env-addon" / config.ADDON_NAME))


@pytest.fixture
def data_dir(tmp_path: Path) -> Path:
    return tmp_path / "data"


@pytest.fixture
def addon(tmp_path: Path) -> Path:
    """An installed-looking FrameCraft addon folder."""
    return make_addon(tmp_path / "AddOns")


@pytest.fixture
def validator() -> FakeValidator:
    return FakeValidator()


@pytest.fixture
def service(data_dir: Path, addon: Path, validator: FakeValidator) -> DeploymentService:
    """A service whose target is already configured to the temporary addon folder."""
    svc = make_service(data_dir, validator=validator)
    svc.set_target(addon)
    return svc
