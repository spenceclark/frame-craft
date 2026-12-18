"""Studio's local panel library (docs/spec.md section 7 "Saved data", docs/contracts.md section 7).

Panels are drafts owned by Studio. They live in one JSON file under the data directory and are
written atomically. Nothing in this module touches the addon folder: a draft only reaches the
game when the deployment service publishes the enabled set (``framecraft.deployment``).

This module also holds the small file helpers shared with the deployment service (atomic
write through a temporary sibling, replace with retry for Windows file locks, quarantine of
corrupt JSON files). It never imports ``framecraft.deployment``.
"""

from __future__ import annotations

import contextlib
import json
import logging
import os
import time
import unicodedata
import uuid
from collections.abc import Callable, Generator, Mapping, Sequence
from dataclasses import dataclass, replace
from datetime import UTC, datetime
from pathlib import Path
from typing import Final, Literal, TypedDict, cast

from filelock import FileLock, Timeout

from framecraft import config

__all__ = [
    "DeployedPanel",
    "InvalidPanelError",
    "Panel",
    "PanelJson",
    "PanelLimitError",
    "PanelNotFoundError",
    "PanelStatus",
    "PanelStore",
    "StoreBusyError",
    "StoreWriteError",
    "StudioError",
    "atomic_write_bytes",
    "dump_json",
    "locked",
    "check_prompt",
    "check_source",
    "check_title",
    "example_panel_id",
    "format_timestamp",
    "load_json_object",
    "panel_status",
    "panel_to_json",
    "quarantine",
    "replace_with_retry",
    "utc_now",
    "write_temp_sibling",
]

_LOG: Final = logging.getLogger(__name__)

PANELS_FILE_NAME: Final = "panels.json"
PANELS_LOCK_NAME: Final = "panels.lock"
STORE_VERSION: Final = 1
DEFAULT_LOCK_TIMEOUT: Final = 5.0
DEFAULT_REPLACE_ATTEMPTS: Final = 5
DEFAULT_REPLACE_BACKOFF: Final = 0.05
_MAX_STORE_FILE_BYTES: Final = 64 * 1024 * 1024
MAX_PROMPT_CHARS: Final = 4000
"""Longest stored panel description: the same limit Studio's prompt box and the generator use."""
_FORBIDDEN_TITLE_CATEGORIES: Final = frozenset({"Cc", "Cs", "Zl", "Zp"})
_EXAMPLE_NAMESPACE: Final = uuid.UUID("6f1f0f52-8b0c-5d0e-9a53-2f7c1f3b6a10")

type PanelStatus = Literal["draft", "deployed", "modified"]
type Clock = Callable[[], datetime]
type Sleep = Callable[[float], None]


# -- errors ----------------------------------------------------------------------------------


class StudioError(Exception):
    """Base class for errors the API reports as ``{"error": {code, message, details}}``."""

    code: str = "error"

    def __init__(self, message: str, *, details: object = None) -> None:
        super().__init__(message)
        self.message: str = message
        self.details: object = details


class PanelNotFoundError(StudioError):
    code = "panel_not_found"


class PanelLimitError(StudioError):
    code = "panel_limit"


class InvalidPanelError(StudioError):
    """Title or source breaks a bound of the panel library (before any Lua validation)."""

    code = "invalid_panel"


class StoreBusyError(StudioError):
    """Another thread or process held the store lock for longer than the timeout."""

    code = "store_busy"


class StoreWriteError(StudioError):
    """Studio could not write its own data directory."""

    code = "store_write_failed"


# -- records ---------------------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class Panel:
    """One saved panel definition (a draft until it is deployed).

    ``prompt`` is the description the panel was generated from, kept so Studio can show it
    again when the panel is reopened. It stays in Studio: it never reaches the deployed file
    and does not count as a change to deploy. ``""`` means none is known.
    """

    id: str
    title: str
    source: str
    enabled: bool
    created_at: str
    updated_at: str
    prompt: str = ""


@dataclass(frozen=True, slots=True)
class DeployedPanel:
    """What the deployed file holds for one panel: exactly these three strings."""

    id: str
    title: str
    source: str


class PanelJson(TypedDict):
    """The ``Panel`` object of docs/contracts.md section 7."""

    id: str
    title: str
    source: str
    enabled: bool
    created_at: str
    updated_at: str
    status: PanelStatus
    prompt: str


def panel_status(panel: Panel, deployed: Mapping[str, DeployedPanel]) -> PanelStatus:
    """Status of a library panel against the last committed deployment manifest."""
    current = deployed.get(panel.id)
    if current is None:
        return "draft"
    if panel.enabled and panel.title == current.title and panel.source == current.source:
        return "deployed"
    return "modified"


def panel_to_json(panel: Panel, status: PanelStatus) -> PanelJson:
    return {
        "id": panel.id,
        "title": panel.title,
        "source": panel.source,
        "enabled": panel.enabled,
        "created_at": panel.created_at,
        "updated_at": panel.updated_at,
        "status": status,
        "prompt": panel.prompt,
    }


def example_panel_id(name: str) -> str:
    """Stable id for a checked-in example, so redeploying it keeps its in-game settings."""
    return str(uuid.uuid5(_EXAMPLE_NAMESPACE, f"framecraft-example:{name}"))


# -- time ------------------------------------------------------------------------------------


def utc_now() -> datetime:
    return datetime.now(UTC)


def format_timestamp(moment: datetime) -> str:
    """UTC ISO 8601 with second precision and a ``Z`` suffix."""
    return moment.astimezone(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


# -- field checks ----------------------------------------------------------------------------


def check_title(title: object) -> str:
    """Return the trimmed title or raise ``InvalidPanelError``."""
    if not isinstance(title, str):
        raise InvalidPanelError("The title must be text.", details={"field": "title"})
    cleaned = title.strip()
    if not cleaned:
        raise InvalidPanelError("The title is empty.", details={"field": "title"})
    if len(cleaned) > config.MAX_TITLE_CHARS:
        raise InvalidPanelError(
            f"The title is longer than {config.MAX_TITLE_CHARS} characters.",
            details={"field": "title", "limit": config.MAX_TITLE_CHARS},
        )
    if any(unicodedata.category(ch) in _FORBIDDEN_TITLE_CATEGORIES for ch in cleaned):
        raise InvalidPanelError(
            "The title contains control characters or line breaks.", details={"field": "title"}
        )
    return cleaned


def check_source(source: object) -> str:
    """Return the source unchanged or raise ``InvalidPanelError`` (size and encoding only)."""
    if not isinstance(source, str):
        raise InvalidPanelError("The source must be text.", details={"field": "source"})
    try:
        size = len(source.encode("utf-8"))
    except UnicodeEncodeError as exc:
        raise InvalidPanelError(
            "The source is not valid Unicode text.", details={"field": "source"}
        ) from exc
    if size > config.MAX_SOURCE_BYTES:
        raise InvalidPanelError(
            f"The source is larger than {config.MAX_SOURCE_BYTES} bytes.",
            details={"field": "source", "limit": config.MAX_SOURCE_BYTES, "size": size},
        )
    if not source.strip():
        raise InvalidPanelError("The source is empty.", details={"field": "source"})
    return source


def check_prompt(prompt: object) -> str:
    """Return the stored form of a panel description (trimmed) or raise ``InvalidPanelError``."""
    if not isinstance(prompt, str):
        raise InvalidPanelError("The description must be text.", details={"field": "prompt"})
    cleaned = prompt.strip()
    if len(cleaned) > MAX_PROMPT_CHARS:
        raise InvalidPanelError(
            f"The description is longer than {MAX_PROMPT_CHARS} characters.",
            details={"field": "prompt", "limit": MAX_PROMPT_CHARS},
        )
    try:
        cleaned.encode("utf-8")
    except UnicodeEncodeError as exc:
        raise InvalidPanelError(
            "The description is not valid Unicode text.", details={"field": "prompt"}
        ) from exc
    return cleaned


def _check_id(panel_id: str) -> str:
    try:
        canonical = str(uuid.UUID(panel_id))
    except (ValueError, AttributeError, TypeError) as exc:
        raise InvalidPanelError("The panel id must be a UUID.", details={"field": "id"}) from exc
    if canonical != panel_id:
        raise InvalidPanelError(
            "The panel id must be a lower-case UUID with dashes.", details={"field": "id"}
        )
    return canonical


# -- file helpers shared with the deployment service -------------------------------------------


def write_temp_sibling(target: Path, data: bytes, *, tag: str | None = None) -> Path:
    """Write ``data`` to a new file next to ``target``, flush, fsync and close it.

    The file is created exclusively (never follows or overwrites an existing name) and is
    removed again when the write fails. Returns the temporary path.
    """
    suffix = tag if tag is not None else uuid.uuid4().hex
    temp = target.with_name(f"{target.name}.{suffix}.tmp")
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_BINARY", 0)
    descriptor = os.open(temp, flags, 0o644)
    try:
        with os.fdopen(descriptor, "wb") as handle:
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
    except BaseException:
        with contextlib.suppress(OSError):
            temp.unlink()
        raise
    return temp


def replace_with_retry(
    source: Path,
    target: Path,
    *,
    attempts: int = DEFAULT_REPLACE_ATTEMPTS,
    backoff: float = DEFAULT_REPLACE_BACKOFF,
    sleep: Sleep = time.sleep,
) -> None:
    """``os.replace`` with a short exponential backoff on ``PermissionError``.

    On Windows a file that another program holds open cannot be replaced; that shows up as
    ``PermissionError``. The last error is re-raised. ``target`` is never removed or truncated.
    """
    tries = max(1, attempts)
    for attempt in range(tries):
        try:
            os.replace(source, target)
        except PermissionError:
            if attempt + 1 >= tries:
                raise
            sleep(backoff * (2**attempt))
        else:
            return


def atomic_write_bytes(
    target: Path,
    data: bytes,
    *,
    attempts: int = DEFAULT_REPLACE_ATTEMPTS,
    backoff: float = DEFAULT_REPLACE_BACKOFF,
    sleep: Sleep = time.sleep,
) -> None:
    """Replace ``target`` with ``data`` through a fsynced temporary sibling."""
    target.parent.mkdir(parents=True, exist_ok=True)
    temp = write_temp_sibling(target, data)
    try:
        replace_with_retry(temp, target, attempts=attempts, backoff=backoff, sleep=sleep)
    except BaseException:
        with contextlib.suppress(OSError):
            temp.unlink()
        raise


def quarantine(path: Path, *, clock: Clock = utc_now) -> Path | None:
    """Rename a corrupt file aside (``name.corrupt-<time>-<n>``). Never raises."""
    stamp = clock().astimezone(UTC).strftime("%Y%m%dT%H%M%SZ")
    for index in range(100):
        candidate = path.with_name(f"{path.name}.corrupt-{stamp}-{index}")
        if candidate.exists():
            continue
        try:
            os.replace(path, candidate)
        except OSError as exc:
            _LOG.warning("could not quarantine %s: %s", path, exc)
            return None
        _LOG.warning("quarantined corrupt file %s as %s", path, candidate.name)
        return candidate
    return None


def load_json_object(path: Path, *, clock: Clock = utc_now) -> dict[str, object] | None:
    """Read a JSON object from ``path``.

    Returns ``None`` when the file is missing. A file that cannot be decoded, or does not hold
    an object, is quarantined and ``None`` is returned. A file that cannot be read for another
    reason (for example a lock) raises ``StoreWriteError`` and is left alone.
    """
    try:
        with path.open("rb") as handle:
            raw = handle.read(_MAX_STORE_FILE_BYTES + 1)
    except FileNotFoundError:
        return None
    except OSError as exc:
        raise StoreWriteError(f"Studio could not read {path.name}: {exc}") from exc
    try:
        if len(raw) > _MAX_STORE_FILE_BYTES:
            raise ValueError("file is too large")
        parsed: object = json.loads(raw.decode("utf-8"))
        if not isinstance(parsed, dict):
            raise ValueError("top level is not an object")
    except ValueError, RecursionError:
        quarantine(path, clock=clock)
        return None
    return cast(dict[str, object], parsed)


def dump_json(value: object) -> bytes:
    """Deterministic, ASCII-only JSON bytes (lone surrogates survive as escapes)."""
    return (json.dumps(value, ensure_ascii=True, indent=1) + "\n").encode("ascii")


@contextlib.contextmanager
def locked(path: Path, timeout: float, busy: Callable[[], StudioError]) -> Generator[None]:
    """Hold an inter-process file lock; raise ``busy()`` when it is not free in time."""
    path.parent.mkdir(parents=True, exist_ok=True)
    lock = FileLock(str(path), timeout=timeout)
    try:
        lock.acquire()
    except Timeout as exc:
        raise busy() from exc
    try:
        yield
    finally:
        lock.release()


# -- the store -------------------------------------------------------------------------------


def _panel_from_json(raw: object) -> Panel:
    if not isinstance(raw, dict):
        raise ValueError("panel record is not an object")
    record = cast(dict[str, object], raw)
    panel_id = record.get("id")
    title = record.get("title")
    source = record.get("source")
    enabled = record.get("enabled")
    created_at = record.get("created_at")
    updated_at = record.get("updated_at")
    if not (
        isinstance(panel_id, str)
        and isinstance(title, str)
        and isinstance(source, str)
        and isinstance(enabled, bool)
        and isinstance(created_at, str)
        and isinstance(updated_at, str)
    ):
        raise ValueError("panel record has missing or wrongly typed fields")
    if str(uuid.UUID(panel_id)) != panel_id:
        raise ValueError("panel id is not a canonical UUID")
    for text in (title, source, created_at, updated_at):
        text.encode("utf-8")  # unpaired surrogates raise UnicodeEncodeError, a ValueError
    # The description came later and is only a convenience: a record without one (written
    # before it existed) or with an unusable one still loads, with no description.
    prompt = record.get("prompt")
    if not isinstance(prompt, str):
        prompt = ""
    try:
        prompt.encode("utf-8")
    except UnicodeEncodeError:
        prompt = ""
    return Panel(panel_id, title, source, enabled, created_at, updated_at, prompt)


def _panel_record(panel: Panel) -> dict[str, object]:
    return {
        "id": panel.id,
        "title": panel.title,
        "source": panel.source,
        "enabled": panel.enabled,
        "created_at": panel.created_at,
        "updated_at": panel.updated_at,
        "prompt": panel.prompt,
    }


class PanelStore:
    """The panel library in ``<root>/panels.json``.

    ``root`` is injectable (production passes ``config.data_dir()``). Every mutation is a
    read-modify-write under an inter-process lock and ends in one atomic file replacement.
    """

    def __init__(
        self,
        root: Path,
        *,
        max_panels: int = config.MAX_PANELS,
        clock: Clock = utc_now,
        lock_timeout: float = DEFAULT_LOCK_TIMEOUT,
    ) -> None:
        self.root: Final = root
        self.path: Final = root / PANELS_FILE_NAME
        self.max_panels: Final = max_panels
        self._lock_path: Final = root / PANELS_LOCK_NAME
        self._clock: Final = clock
        self._lock_timeout: Final = lock_timeout

    # -- reading -----------------------------------------------------------------------------

    def list_panels(self) -> list[Panel]:
        """All panels in creation order. A corrupt store file is quarantined and reads empty."""
        return self._read()

    def get(self, panel_id: str) -> Panel:
        for panel in self._read():
            if panel.id == panel_id:
                return panel
        raise PanelNotFoundError("There is no panel with this id.", details={"id": panel_id})

    # -- writing -----------------------------------------------------------------------------

    def create(
        self,
        title: str,
        source: str,
        *,
        enabled: bool = True,
        panel_id: str | None = None,
        prompt: str = "",
    ) -> Panel:
        clean_title = check_title(title)
        clean_source = check_source(source)
        clean_prompt = check_prompt(prompt)
        new_id = _check_id(panel_id) if panel_id is not None else str(uuid.uuid4())
        with self._mutating() as panels:
            if any(panel.id == new_id for panel in panels):
                raise InvalidPanelError(
                    "A panel with this id already exists.", details={"field": "id", "id": new_id}
                )
            self._require_room(panels)
            now = format_timestamp(self._clock())
            panel = Panel(new_id, clean_title, clean_source, bool(enabled), now, now, clean_prompt)
            panels.append(panel)
        return panel

    def update(
        self,
        panel_id: str,
        *,
        title: str | None = None,
        source: str | None = None,
        enabled: bool | None = None,
        prompt: str | None = None,
    ) -> Panel:
        """Change any of title, source, enabled and prompt. ``None`` leaves a field as it is."""
        clean_title = check_title(title) if title is not None else None
        clean_source = check_source(source) if source is not None else None
        clean_prompt = check_prompt(prompt) if prompt is not None else None
        with self._mutating() as panels:
            index = self._index(panels, panel_id)
            current = panels[index]
            changed = replace(
                current,
                title=current.title if clean_title is None else clean_title,
                source=current.source if clean_source is None else clean_source,
                enabled=current.enabled if enabled is None else bool(enabled),
                prompt=current.prompt if clean_prompt is None else clean_prompt,
            )
            if changed != current:
                changed = replace(changed, updated_at=format_timestamp(self._clock()))
                panels[index] = changed
        return changed

    def upsert(
        self,
        panel_id: str,
        *,
        title: str,
        source: str,
        enabled: bool = True,
        prompt: str | None = None,
    ) -> Panel:
        """Create the panel with this exact id, or overwrite its title, source and enabled.

        ``prompt`` ``None`` keeps an existing panel's description (a new panel gets none).
        """
        clean_title = check_title(title)
        clean_source = check_source(source)
        clean_prompt = check_prompt(prompt) if prompt is not None else None
        wanted_id = _check_id(panel_id)
        with self._mutating() as panels:
            now = format_timestamp(self._clock())
            for index, current in enumerate(panels):
                if current.id == wanted_id:
                    changed = replace(
                        current,
                        title=clean_title,
                        source=clean_source,
                        enabled=bool(enabled),
                        prompt=current.prompt if clean_prompt is None else clean_prompt,
                    )
                    if changed != current:
                        changed = replace(changed, updated_at=now)
                        panels[index] = changed
                    return changed
            self._require_room(panels)
            panel = Panel(
                wanted_id, clean_title, clean_source, bool(enabled), now, now, clean_prompt or ""
            )
            panels.append(panel)
        return panel

    def delete(self, panel_id: str) -> None:
        with self._mutating() as panels:
            del panels[self._index(panels, panel_id)]

    def duplicate(self, panel_id: str, *, title: str | None = None, enabled: bool = False) -> Panel:
        """Copy a panel under a new id. The copy starts disabled unless asked otherwise."""
        clean_title = check_title(title) if title is not None else None
        with self._mutating() as panels:
            original = panels[self._index(panels, panel_id)]
            self._require_room(panels)
            if clean_title is None:
                suffix = " copy"
                clean_title = original.title[: config.MAX_TITLE_CHARS - len(suffix)] + suffix
            now = format_timestamp(self._clock())
            panel = Panel(
                str(uuid.uuid4()),
                clean_title,
                original.source,
                bool(enabled),
                now,
                now,
                original.prompt,
            )
            panels.append(panel)
        return panel

    # -- internals ---------------------------------------------------------------------------

    def _require_room(self, panels: Sequence[Panel]) -> None:
        if len(panels) >= self.max_panels:
            raise PanelLimitError(
                f"The panel library is full ({self.max_panels} panels). Delete one first.",
                details={"limit": self.max_panels},
            )

    @staticmethod
    def _index(panels: Sequence[Panel], panel_id: str) -> int:
        for index, panel in enumerate(panels):
            if panel.id == panel_id:
                return index
        raise PanelNotFoundError("There is no panel with this id.", details={"id": panel_id})

    def _read(self) -> list[Panel]:
        data = load_json_object(self.path, clock=self._clock)
        if data is None:
            return []
        try:
            raw_panels = data.get("panels")
            if data.get("version") != STORE_VERSION or not isinstance(raw_panels, list):
                raise ValueError("unknown store layout")
            panels = [_panel_from_json(item) for item in cast(list[object], raw_panels)]
            if len({panel.id for panel in panels}) != len(panels):
                raise ValueError("duplicate panel ids")
        except ValueError:
            quarantine(self.path, clock=self._clock)
            return []
        return panels

    def _write(self, panels: Sequence[Panel]) -> None:
        payload = {"version": STORE_VERSION, "panels": [_panel_record(p) for p in panels]}
        try:
            atomic_write_bytes(self.path, dump_json(payload))
        except OSError as exc:
            raise StoreWriteError(f"Studio could not save the panel library: {exc}") from exc

    @contextlib.contextmanager
    def _mutating(self) -> Generator[list[Panel]]:
        """Yield the current panels for in-place change; write them back on a clean exit."""
        with locked(self._lock_path, self._lock_timeout, _store_busy):
            panels = self._read()
            before = list(panels)
            yield panels
            if panels != before:
                self._write(panels)


def _store_busy() -> StudioError:
    return StoreBusyError("The panel library is busy. Try again in a moment.")
