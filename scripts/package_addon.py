"""Build the installable FrameCraft addon (docs/contracts.md section 6).

Layout of the build, all under ``dist/FrameCraft/``::

    FrameCraft.toc            generated here, never hand written
    openui/...                lua/openui/files.txt, in list order
    Library.lua               lua/generated/Library.lua, when it exists
    framecraft/...            lua/framecraft/files.txt, in list order
    bootstrap.lua ...         addon/FrameCraft/files.txt (Generated.lua before Main.lua)

plus ``dist/FrameCraft-<version>.zip`` with the same tree under ``FrameCraft/``. The output is
deterministic: list order is load order, text is UTF-8 with LF line endings, and the zip uses
fixed timestamps and modes.

Usage::

    uv run --no-sync python scripts/package_addon.py                # build dist/
    uv run --no-sync python scripts/package_addon.py --install      # build, then copy to the game
    uv run --no-sync python scripts/package_addon.py --install --target D:/tmp/AddOns/FrameCraft

``--install`` replaces the runtime files of an existing FrameCraft folder and removes runtime
files that are no longer part of the build, but it never overwrites an existing ``Generated.lua``:
after the first install that file belongs to the deployment service.
"""

from __future__ import annotations

import argparse
import contextlib
import os
import shutil
import sys
import zipfile
from collections.abc import Sequence
from dataclasses import dataclass
from pathlib import Path, PurePosixPath
from typing import Final, cast

from framecraft import config

__all__ = [
    "Build",
    "BuildError",
    "BuildFile",
    "InstallError",
    "InstallReport",
    "SourceLayout",
    "collect",
    "install",
    "main",
    "read_toc_files",
    "render_toc",
    "write_dist",
]

OPENUI_PREFIX: Final = "openui"
FRAMECRAFT_PREFIX: Final = "framecraft"
LIBRARY_FILE: Final = "Library.lua"
MAIN_FILE: Final = "Main.lua"
ADDON_NOTES: Final = (
    "OpenUI Lang panels deployed from FrameCraft Studio. Type /framecraft for commands."
)
# Directories of the installed addon that hold nothing but files copied by this script.
_OWNED_DIRS: Final = (OPENUI_PREFIX, FRAMECRAFT_PREFIX)
_ZIP_TIMESTAMP: Final = (1980, 1, 1, 0, 0, 0)
_ZIP_FILE_MODE: Final = 0o100644
_TEMP_SUFFIX: Final = ".fc-install-tmp"


class BuildError(RuntimeError):
    """The sources cannot be turned into a valid addon build."""


class InstallError(RuntimeError):
    """The install target is not a folder this script may write to."""


@dataclass(frozen=True, slots=True)
class SourceLayout:
    """Where the Lua sources come from. Tests point this at a temporary tree."""

    openui_dir: Path
    library_lua: Path
    framecraft_dir: Path
    addon_dir: Path

    @classmethod
    def from_repo(cls, root: Path | None = None) -> SourceLayout:
        base = config.REPO_ROOT if root is None else root
        return cls(
            openui_dir=base / "lua" / "openui",
            library_lua=base / "lua" / "generated" / LIBRARY_FILE,
            framecraft_dir=base / "lua" / "framecraft",
            addon_dir=base / "addon" / "FrameCraft",
        )


@dataclass(frozen=True, slots=True)
class BuildFile:
    """One file of the build: its path inside ``FrameCraft/`` and its exact bytes."""

    relative: PurePosixPath
    data: bytes


@dataclass(frozen=True, slots=True)
class Build:
    """A complete addon build held in memory."""

    version: str
    toc: str
    lua_files: tuple[BuildFile, ...]  # load order, exactly the order of the .toc
    warnings: tuple[str, ...]

    @property
    def toc_file(self) -> BuildFile:
        return BuildFile(PurePosixPath(config.TOC_FILE_NAME), self.toc.encode("utf-8"))

    @property
    def files(self) -> tuple[BuildFile, ...]:
        """Every file of the build: the Lua files in load order, then the .toc."""
        return (*self.lua_files, self.toc_file)


@dataclass(frozen=True, slots=True)
class InstallReport:
    """What ``install`` did, as paths relative to the target folder."""

    target: Path
    written: tuple[str, ...]
    unchanged: tuple[str, ...]
    removed: tuple[str, ...]
    generated_kept: bool  # an existing Generated.lua was left untouched


# -- collecting ---------------------------------------------------------------------------


def _relative_name(raw: str, listing: Path) -> PurePosixPath:
    """Validate one ``files.txt`` entry and return it as a relative POSIX path."""
    name = raw.replace("\\", "/")
    path = PurePosixPath(name)
    bad = (
        not name
        or name.startswith("/")
        or ":" in name
        or any(part in ("", ".", "..") for part in path.parts)
        or path.suffix != ".lua"
    )
    if bad:
        raise BuildError(f"{listing}: {raw!r} is not a relative .lua file name")
    return path


def _read_list(directory: Path) -> list[PurePosixPath]:
    """Read a ``files.txt`` load-order list. A missing list means no files."""
    listing = directory / "files.txt"
    if not listing.is_file():
        return []
    names: list[PurePosixPath] = []
    seen: set[str] = set()
    for raw in listing.read_text(encoding="utf-8-sig").splitlines():
        entry = raw.split("#", 1)[0].strip()
        if not entry:
            continue
        name = _relative_name(entry, listing)
        key = name.as_posix().lower()
        if key in seen:
            raise BuildError(f"{listing}: {entry!r} is listed twice")
        seen.add(key)
        names.append(name)
    return names


def _read_lua(path: Path) -> bytes:
    """Read a Lua source file as UTF-8 without BOM and with LF line endings."""
    try:
        text = path.read_bytes().decode("utf-8-sig")
    except UnicodeDecodeError as exc:
        raise BuildError(f"{path} is not valid UTF-8: {exc}") from exc
    return text.replace("\r\n", "\n").replace("\r", "\n").encode("utf-8")


def _shared_files(directory: Path, prefix: str, warnings: list[str]) -> list[BuildFile]:
    """Files of a shared Lua directory. Other workstreams fill these while we build, so a
    listed file that is not on disk yet is left out with a warning instead of failing."""
    files: list[BuildFile] = []
    for name in _read_list(directory):
        source = directory.joinpath(*name.parts)
        if not source.is_file():
            warnings.append(f"{source} is listed in files.txt but does not exist; left out")
            continue
        files.append(BuildFile(PurePosixPath(prefix) / name, _read_lua(source)))
    return files


def _addon_files(directory: Path) -> list[BuildFile]:
    names = _read_list(directory)
    order = [name.as_posix() for name in names]
    for required in (config.GENERATED_FILE_NAME, MAIN_FILE):
        if required not in order:
            raise BuildError(f"{directory / 'files.txt'} must list {required}")
    if order.index(config.GENERATED_FILE_NAME) > order.index(MAIN_FILE):
        raise BuildError(
            f"{directory / 'files.txt'}: {config.GENERATED_FILE_NAME} must come before {MAIN_FILE}"
        )
    files: list[BuildFile] = []
    for name in names:
        top = name.parts[0].lower()
        if top in _OWNED_DIRS or name.as_posix().lower() in (
            LIBRARY_FILE.lower(),
            config.TOC_FILE_NAME.lower(),
        ):
            raise BuildError(f"addon file {name} collides with a generated path of the build")
        source = directory.joinpath(*name.parts)
        if not source.is_file():
            raise BuildError(f"{source} is listed in files.txt but does not exist")
        files.append(BuildFile(name, _read_lua(source)))
    return files


def render_toc(
    lua_paths: Sequence[PurePosixPath],
    *,
    version: str | None = None,
    interface: int | None = None,
) -> str:
    """The ``FrameCraft.toc`` text for the given load order.

    File paths use backslashes, the form every working addon in the Forever client uses.
    """
    header = [
        f"## Interface: {config.INTERFACE_VERSION if interface is None else interface}",
        f"## Title: {config.ADDON_NAME}",
        f"## Notes: {ADDON_NOTES}",
        f"## Version: {config.ADDON_VERSION if version is None else version}",
        "## SavedVariables: FrameCraftDB, FrameCraftProbe",
        f"## X-FrameCraft-Schema: {config.GENERATED_SCHEMA_VERSION}",
        f"## X-FrameCraft-Library: {config.LIBRARY_VERSION}",
        "",
    ]
    body = ["\\".join(path.parts) for path in lua_paths]
    return "\n".join([*header, *body]) + "\n"


def collect(layout: SourceLayout | None = None, *, version: str | None = None) -> Build:
    """Read the load-order lists and sources and assemble the build in memory."""
    src = SourceLayout.from_repo() if layout is None else layout
    warnings: list[str] = []
    lua_files = _shared_files(src.openui_dir, OPENUI_PREFIX, warnings)
    if not lua_files:
        warnings.append("no OpenUI runtime files yet (lua/openui/files.txt is empty or missing)")
    if src.library_lua.is_file():
        lua_files.append(BuildFile(PurePosixPath(LIBRARY_FILE), _read_lua(src.library_lua)))
    else:
        warnings.append(f"{src.library_lua} does not exist; the build has no component library")
    renderer = _shared_files(src.framecraft_dir, FRAMECRAFT_PREFIX, warnings)
    if not renderer:
        warnings.append("no renderer files yet (lua/framecraft/files.txt is empty or missing)")
    lua_files.extend(renderer)
    lua_files.extend(_addon_files(src.addon_dir))

    seen: set[str] = set()
    for item in lua_files:
        key = item.relative.as_posix().lower()
        if key in seen:
            raise BuildError(f"{item.relative} appears twice in the build")
        seen.add(key)

    resolved = config.ADDON_VERSION if version is None else version
    toc = render_toc([item.relative for item in lua_files], version=resolved)
    return Build(version=resolved, toc=toc, lua_files=tuple(lua_files), warnings=tuple(warnings))


# -- writing dist -------------------------------------------------------------------------


def write_dist(build: Build, dist_dir: Path | None = None) -> tuple[Path, Path]:
    """Write ``<dist>/FrameCraft/`` and ``<dist>/FrameCraft-<version>.zip``; return both paths."""
    dist = config.DIST_DIR if dist_dir is None else dist_dir
    folder = dist / config.ADDON_NAME
    if folder.exists():
        shutil.rmtree(folder)
    for item in build.files:
        destination = folder.joinpath(*item.relative.parts)
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_bytes(item.data)

    archive = dist / f"{config.ADDON_NAME}-{build.version}.zip"
    with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        for item in sorted(build.files, key=lambda f: f.relative.as_posix()):
            info = zipfile.ZipInfo(
                f"{config.ADDON_NAME}/{item.relative.as_posix()}", date_time=_ZIP_TIMESTAMP
            )
            info.compress_type = zipfile.ZIP_DEFLATED
            info.create_system = 3  # same header bytes on every platform
            info.external_attr = _ZIP_FILE_MODE << 16
            zf.writestr(info, item.data, compresslevel=9)
    return folder, archive


# -- installing ---------------------------------------------------------------------------


def read_toc_files(toc_path: Path) -> list[PurePosixPath]:
    """The file list of an installed ``.toc`` as relative POSIX paths (unsafe entries dropped)."""
    files: list[PurePosixPath] = []
    for raw in toc_path.read_text(encoding="utf-8-sig", errors="replace").splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        name = line.replace("\\", "/")
        path = PurePosixPath(name)
        if name.startswith("/") or ":" in name or any(p in ("", ".", "..") for p in path.parts):
            continue
        files.append(path)
    return files


def _toc_has_schema(toc_path: Path) -> bool:
    for raw in toc_path.read_text(encoding="utf-8-sig", errors="replace").splitlines():
        if raw.strip().lower().startswith("## x-framecraft-schema:"):
            return True
    return False


def _check_target(target: Path) -> None:
    if target.name != config.ADDON_NAME:
        raise InstallError(f"install target must be a folder named {config.ADDON_NAME}: {target}")
    if not target.parent.is_dir():
        raise InstallError(f"the AddOns folder does not exist: {target.parent}")
    if target.is_symlink() or (target.exists() and not target.is_dir()):
        raise InstallError(f"install target is not a plain folder: {target}")
    if target.is_dir() and any(target.iterdir()):
        toc = target / config.TOC_FILE_NAME
        if not toc.is_file() or not _toc_has_schema(toc):
            raise InstallError(
                f"{target} exists but is not a FrameCraft install (no {config.TOC_FILE_NAME} "
                "with X-FrameCraft-Schema); refusing to write into it"
            )


def _stale_files(target: Path, keep: set[str]) -> list[PurePosixPath]:
    """Runtime files of an earlier install that the new build no longer has."""
    candidates: dict[str, PurePosixPath] = {}
    toc = target / config.TOC_FILE_NAME
    if toc.is_file():
        for path in read_toc_files(toc):
            candidates[path.as_posix().lower()] = path
    for owned in _OWNED_DIRS:
        base = target / owned
        if base.is_dir() and not base.is_symlink():
            for found in sorted(base.rglob("*")):
                if found.is_file() and not found.is_symlink():
                    rel = PurePosixPath(found.relative_to(target).as_posix())
                    candidates[rel.as_posix().lower()] = rel
    protected = {*keep, config.GENERATED_FILE_NAME.lower(), config.TOC_FILE_NAME.lower()}
    return [path for key, path in sorted(candidates.items()) if key not in protected]


def _replace_file(destination: Path, data: bytes) -> None:
    temp = destination.with_name(destination.name + _TEMP_SUFFIX)
    try:
        temp.write_bytes(data)
        os.replace(temp, destination)
    finally:
        with contextlib.suppress(OSError):
            temp.unlink(missing_ok=True)


def install(build: Build, target: Path | None = None) -> InstallReport:
    """Copy the build into an addon folder named ``FrameCraft``.

    Runtime files are replaced, runtime files of an earlier install that are gone from the
    build are removed, and an existing ``Generated.lua`` is never touched.
    """
    folder = config.addon_dir() if target is None else target
    _check_target(folder)
    folder.mkdir(exist_ok=True)

    keep = {item.relative.as_posix().lower() for item in build.files}
    removed: list[str] = []
    for stale in _stale_files(folder, keep):
        victim = folder.joinpath(*stale.parts)
        if victim.is_file() and not victim.is_symlink():
            victim.unlink()
            removed.append(stale.as_posix())
    for owned in _OWNED_DIRS:
        base = folder / owned
        if base.is_dir() and not base.is_symlink():
            for sub in sorted((p for p in base.rglob("*") if p.is_dir()), reverse=True):
                with contextlib.suppress(OSError):
                    sub.rmdir()  # only succeeds when empty

    written: list[str] = []
    unchanged: list[str] = []
    generated_kept = False
    for item in build.files:  # Lua files first, the .toc last
        name = item.relative.as_posix()
        destination = folder.joinpath(*item.relative.parts)
        if name == config.GENERATED_FILE_NAME and (
            destination.exists() or destination.is_symlink()
        ):
            generated_kept = True
            continue
        if destination.is_symlink() or destination.is_dir():
            raise InstallError(f"refusing to replace {destination}: not a regular file")
        if destination.is_file() and destination.read_bytes() == item.data:
            unchanged.append(name)
            continue
        destination.parent.mkdir(parents=True, exist_ok=True)
        _replace_file(destination, item.data)
        written.append(name)
    return InstallReport(
        target=folder,
        written=tuple(written),
        unchanged=tuple(unchanged),
        removed=tuple(removed),
        generated_kept=generated_kept,
    )


# -- command line -------------------------------------------------------------------------


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Build (and optionally install) the addon.")
    parser.add_argument("--dist", type=Path, default=None, help="output folder (default: dist/)")
    parser.add_argument(
        "--install", action="store_true", help="copy the build into the game's AddOns folder"
    )
    parser.add_argument(
        "--target",
        type=Path,
        default=None,
        help=f"install folder, must be named FrameCraft (default: {config.DEFAULT_ADDON_DIR})",
    )
    args = parser.parse_args(argv)
    dist = cast(Path | None, args.dist)
    target = cast(Path | None, args.target)
    do_install = cast(bool, args.install)
    if target is not None and not do_install:
        parser.error("--target needs --install")

    try:
        build = collect()
        folder, archive = write_dist(build, dist)
    except (BuildError, OSError) as exc:
        print(f"build failed: {exc}", file=sys.stderr)
        return 1
    for warning in build.warnings:
        print(f"warning: {warning}", file=sys.stderr)
    print(f"built {folder} ({len(build.files)} files)")
    print(f"built {archive}")

    if do_install:
        try:
            report = install(build, target)
        except (InstallError, OSError) as exc:
            print(f"install failed: {exc}", file=sys.stderr)
            return 1
        print(
            f"installed to {report.target}: {len(report.written)} written, "
            f"{len(report.unchanged)} unchanged, {len(report.removed)} removed"
        )
        if report.generated_kept:
            print(
                f"kept the existing {config.GENERATED_FILE_NAME} (owned by the deployment service)"
            )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
