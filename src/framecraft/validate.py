"""Trusted validation of OpenUI Lang source with the real Lua runtime and library.

In process: ``validate_source(source)``. For untrusted input use the fixed command, which
``run_validator`` wraps with a timeout::

    python -m framecraft.validate < panel.oui     # exit 0 valid, 1 invalid, 2 harness failure

The source arrives on stdin as data only. Nothing from it reaches a command line, a file
path or Lua code. Output is one JSON object (docs/contracts.md section 7).
"""

from __future__ import annotations

import json
import subprocess
import sys
from collections.abc import Mapping, Sequence
from dataclasses import asdict, dataclass, field
from typing import Any, Final, cast

from framecraft import config
from framecraft.luart import LuaHost, LuaHostError

__all__ = [
    "EXIT_HARNESS_FAILURE",
    "EXIT_INVALID",
    "EXIT_VALID",
    "VALIDATOR_COMMAND",
    "ValidationReport",
    "ValidatorUnavailable",
    "run_validator",
    "validate_source",
]

EXIT_VALID: Final = 0
EXIT_INVALID: Final = 1
EXIT_HARNESS_FAILURE: Final = 2
VALIDATOR_COMMAND: Final[tuple[str, ...]] = (sys.executable, "-I", "-m", "framecraft.validate")
_GROUPS: Final = ("openui", "library", "framecraft")
_MAX_REPORTED_ERRORS: Final = 50


class ValidatorUnavailable(RuntimeError):
    """The validation harness itself failed (missing runtime, crash, timeout)."""


@dataclass(frozen=True)
class ValidationReport:
    """Outcome of validating one complete panel definition."""

    ok: bool
    errors: list[dict[str, object]] = field(default_factory=list[dict[str, object]])
    unresolved: list[str] = field(default_factory=list[str])
    orphans: list[str] = field(default_factory=list[str])
    incomplete: bool = False
    node_count: int = 0

    def to_json(self) -> dict[str, object]:
        return asdict(self)

    @classmethod
    def from_json(cls, data: Mapping[str, Any]) -> ValidationReport:
        errors = [dict(cast(Mapping[str, object], e)) for e in _list(data.get("errors"))]
        return cls(
            ok=data.get("ok") is True,
            errors=errors,
            unresolved=[str(name) for name in _list(data.get("unresolved"))],
            orphans=[str(name) for name in _list(data.get("orphans"))],
            incomplete=data.get("incomplete") is True,
            node_count=int(data.get("node_count", 0)),
        )


def _list(value: object) -> list[object]:
    return list(cast(Sequence[object], value)) if isinstance(value, list) else []


def _rejected(code: str, message: str) -> ValidationReport:
    return ValidationReport(ok=False, errors=[{"source": "host", "code": code, "message": message}])


def validate_source(source: str) -> ValidationReport:
    """Parse and validate a complete definition with the shared Lua runtime (Lua 5.1)."""
    if len(source.encode("utf-8", errors="surrogatepass")) > config.MAX_SOURCE_BYTES:
        return _rejected("limit-exceeded", f"source is larger than {config.MAX_SOURCE_BYTES} bytes")
    if not source.strip():
        return _rejected("parse-failed", "source is empty")
    try:
        source.encode("utf-8")
    except UnicodeEncodeError:
        return _rejected("parse-failed", "source is not valid Unicode text")

    try:
        host = LuaHost("5.1", _GROUPS)
        library = host.ns["FrameCraftLibrary"]
        if library is None:
            raise ValidatorUnavailable("lua/generated/Library.lua is missing")
        limits = host.to_lua(
            {
                "maxSourceBytes": config.MAX_SOURCE_BYTES,
                "maxStatements": config.MAX_STATEMENTS,
                "maxNodes": config.MAX_NODES,
                "maxDepth": config.MAX_DEPTH,
            }
        )
        options = host.to_lua({})
        options["limits"] = limits
        options["functions"] = host.ns["FrameCraft"]["Functions"]
        result = host.call("OpenUI.parse", source, library, options)
        deployable = host.call("FrameCraft.isDeployable", result)
        raw = host.to_python(result)
    except LuaHostError as exc:
        raise ValidatorUnavailable(str(exc)) from exc
    if not isinstance(raw, dict):
        raise ValidatorUnavailable("OpenUI.parse did not return a result table")

    # The deployable rule lives in Lua (FrameCraft.isDeployable) so Studio applies the same one.
    ok = (deployable[0] if isinstance(deployable, tuple) else deployable) is True
    errors = [cast(dict[str, object], e) for e in _list(raw.get("errors")) if isinstance(e, dict)]
    unresolved = [str(name) for name in _list(raw.get("unresolved"))]
    incomplete = raw.get("incomplete") is True
    node_count = raw.get("nodeCount")
    return ValidationReport(
        ok=ok,
        errors=errors[:_MAX_REPORTED_ERRORS],
        unresolved=unresolved,
        orphans=[str(name) for name in _list(raw.get("orphans"))],
        incomplete=incomplete,
        node_count=node_count if isinstance(node_count, int) else 0,
    )


def run_validator(source: str, *, timeout: float = 10.0) -> ValidationReport:
    """Validate in a separate process with a time limit. Raises ``ValidatorUnavailable``."""
    try:
        data = source.encode("utf-8")
    except UnicodeEncodeError:
        return _rejected("parse-failed", "source is not valid Unicode text")
    try:
        completed = subprocess.run(
            VALIDATOR_COMMAND,
            input=data,
            capture_output=True,
            timeout=timeout,
            check=False,
            cwd=config.REPO_ROOT,
        )
    except subprocess.TimeoutExpired as exc:
        raise ValidatorUnavailable(f"validation timed out after {timeout:g}s") from exc
    except OSError as exc:
        raise ValidatorUnavailable(f"could not start the validator: {exc}") from exc
    if completed.returncode not in (EXIT_VALID, EXIT_INVALID):
        detail = completed.stderr.decode("utf-8", errors="replace").strip()[-500:]
        raise ValidatorUnavailable(f"validator exited with {completed.returncode}: {detail}")
    try:
        parsed: object = json.loads(completed.stdout.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise ValidatorUnavailable("validator produced unreadable output") from exc
    if not isinstance(parsed, dict):
        raise ValidatorUnavailable("validator produced unreadable output")
    report = ValidationReport.from_json(cast(dict[str, Any], parsed))
    if report.ok != (completed.returncode == EXIT_VALID):
        raise ValidatorUnavailable("validator exit code and report disagree")
    return report


def _main() -> int:
    raw = sys.stdin.buffer.read(config.MAX_SOURCE_BYTES + 1)
    try:
        if len(raw) > config.MAX_SOURCE_BYTES:
            report = _rejected(
                "limit-exceeded", f"source is larger than {config.MAX_SOURCE_BYTES} bytes"
            )
        else:
            try:
                text = raw.decode("utf-8")
            except UnicodeDecodeError:
                report = _rejected("parse-failed", "source is not valid UTF-8")
            else:
                report = validate_source(text)
    except ValidatorUnavailable as exc:
        print(f"validator unavailable: {exc}", file=sys.stderr)
        return EXIT_HARNESS_FAILURE
    sys.stdout.write(json.dumps(report.to_json(), ensure_ascii=True) + "\n")
    return EXIT_VALID if report.ok else EXIT_INVALID


if __name__ == "__main__":
    raise SystemExit(_main())
