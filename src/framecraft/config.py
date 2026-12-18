"""Shared constants and paths. Owned by the foundation workstream (see docs/contracts.md)."""

from __future__ import annotations

import os
from pathlib import Path
from typing import Final

REPO_ROOT: Final = Path(__file__).resolve().parents[2]

LUA_DIR: Final = REPO_ROOT / "lua"
LIBRARY_SPEC_PATH: Final = REPO_ROOT / "library" / "library-spec.json"
GENERATED_LIBRARY_LUA: Final = LUA_DIR / "generated" / "Library.lua"
EXAMPLES_DIR: Final = REPO_ROOT / "examples"
STUDIO_DIR: Final = REPO_ROOT / "studio"
ADDON_SRC_DIR: Final = REPO_ROOT / "addon" / "FrameCraft"
DIST_DIR: Final = REPO_ROOT / "dist"
UPSTREAM_SPEC_DIR: Final = REPO_ROOT / "vendor" / "openui-spec"
UPSTREAM_FIXTURES_DIR: Final = UPSTREAM_SPEC_DIR / "fixtures" / "1.0"

ADDON_NAME: Final = "FrameCraft"
ADDON_VERSION: Final = "0.1.0"
INTERFACE_VERSION: Final = 16001
GENERATED_FILE_NAME: Final = "Generated.lua"
TOC_FILE_NAME: Final = "FrameCraft.toc"
GENERATED_SCHEMA_VERSION: Final = 1
LIBRARY_VERSION: Final = "2.3.0"
OPENUI_SPEC_COMMIT: Final = "b8aa7986387325157c811a0bf2cb11e50ce156a0"

DEFAULT_ADDON_DIR: Final = Path(
    r"D:\Blizzard\World of Warcraft\_forever_\Interface\AddOns\FrameCraft"
)

# Defensive caps (docs/spec.md section 10). Engineering defaults, not OpenUI limits.
MAX_SOURCE_BYTES: Final = 64 * 1024
MAX_STATEMENTS: Final = 256
MAX_NODES: Final = 256
MAX_DEPTH: Final = 24
MAX_PANELS: Final = 20
MAX_TITLE_CHARS: Final = 80

DEFAULT_HOST: Final = "127.0.0.1"
DEFAULT_PORT: Final = 8765

ENV_DATA_DIR: Final = "FRAMECRAFT_DATA_DIR"
ENV_ADDON_DIR: Final = "FRAMECRAFT_ADDON_DIR"
ENV_MODEL: Final = "FRAMECRAFT_MODEL"
ENV_MODELS: Final = "FRAMECRAFT_MODELS"
# Used when neither FRAMECRAFT_MODEL nor FRAMECRAFT_MODELS is set. It is usable only when
# OPENROUTER_API_KEY is in the environment; otherwise Studio stays in example mode.
DEFAULT_MODEL: Final = "openrouter:deepseek/deepseek-v4.1-flash-1214"


def data_dir() -> Path:
    """Studio's own data directory (drafts, panel library, deployment snapshots)."""
    override = os.environ.get(ENV_DATA_DIR)
    return Path(override).expanduser().resolve() if override else REPO_ROOT / ".framecraft"


def addon_dir() -> Path:
    """The installed addon folder that Deploy writes Generated.lua into."""
    override = os.environ.get(ENV_ADDON_DIR)
    return Path(override).expanduser() if override else DEFAULT_ADDON_DIR
