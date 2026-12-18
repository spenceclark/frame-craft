"""The ``framecraft`` command: run Studio, and deploy without a browser or a model key.

    framecraft serve [--host 127.0.0.1] [--port 8765]
    framecraft validate FILE
    framecraft target [PATH]
    framecraft deploy-example NAME
    framecraft deploy
    framecraft rollback
    framecraft status

``target PATH`` once, then ``deploy-example`` is the minimal installation test of docs/spec.md
section 3.1: it saves a checked-in example as an enabled panel under a stable id and writes
``Generated.lua`` through the same validated, atomic path Studio uses. ``rollback`` restores
the previous deployment made by Studio; the file that was there before the very first
deployment is only kept as a copy in the data directory (``snapshots/last-known-good.lua``,
replaced on every deployment). Nothing here reloads the game; type /reload in WoW yourself.

Exit codes: 0 success, 1 the request was refused (invalid panel, no target, conflict),
2 usage or harness failure (validator unavailable, unreadable file).
"""

from __future__ import annotations

import argparse
import importlib.util
import ipaddress
import re
import sys
from collections.abc import Callable, Mapping, Sequence
from pathlib import Path
from typing import Final, cast

from framecraft import config
from framecraft.deployment import (
    DeploymentService,
    DeployResult,
    ValidationReportLike,
    Validator,
    ValidatorUnavailableError,
    default_validator,
)
from framecraft.panels import StudioError, example_panel_id

__all__ = ["build_service", "load_validator", "main"]

EXIT_OK: Final = 0
EXIT_REFUSED: Final = 1
EXIT_FAILURE: Final = 2

_EXAMPLE_NAME: Final = re.compile(r"[A-Za-z0-9][A-Za-z0-9_-]{0,63}\Z")
_EXAMPLE_SUFFIX: Final = ".oui"
_MAX_PRINTED_ERRORS: Final = 20


# -- seams (tests replace these) -----------------------------------------------------------------


def build_service(data_dir: Path | None = None) -> DeploymentService:
    """The service on Studio's data directory, with the usual addon folder as candidate."""
    root = data_dir if data_dir is not None else config.data_dir()
    return DeploymentService(root, default_target=config.addon_dir())


def load_validator() -> Validator:
    """The validator used by ``framecraft validate`` (the fixed Lua harness)."""
    return default_validator


# -- output --------------------------------------------------------------------------------------


def _emit(text: str, *, error: bool = False) -> None:
    """Print one line. Text the console cannot encode is escaped instead of raising."""
    stream = sys.stderr if error else sys.stdout
    encoding = stream.encoding or "utf-8"
    stream.write(text.encode(encoding, "backslashreplace").decode(encoding, "replace") + "\n")


def _diagnostic_line(error: Mapping[str, object]) -> str:
    line, col = error.get("line"), error.get("col")
    where = f"{line}:{col}: " if isinstance(line, int) and isinstance(col, int) else ""
    severity = "warning" if error.get("severity") == "warning" else "error"
    code = error.get("code")
    message = error.get("message")
    statement = error.get("statementId")
    subject = f" [{statement}]" if isinstance(statement, str) and statement else ""
    return f"  {where}{severity} {code}{subject}: {message}"


def _print_diagnostics(details: Mapping[str, object], *, error: bool) -> None:
    raw_errors = details.get("errors")
    if isinstance(raw_errors, list):
        errors = cast(list[object], raw_errors)
        for item in errors[:_MAX_PRINTED_ERRORS]:
            if isinstance(item, Mapping):
                _emit(_diagnostic_line(cast(Mapping[str, object], item)), error=error)
        if len(errors) > _MAX_PRINTED_ERRORS:
            _emit(f"  ... and {len(errors) - _MAX_PRINTED_ERRORS} more", error=error)
    unresolved = details.get("unresolved")
    if isinstance(unresolved, list) and unresolved:
        names = ", ".join(str(name) for name in cast(list[object], unresolved))
        _emit(f"  unresolved names: {names}", error=error)
    if details.get("incomplete") is True:
        _emit("  the definition is incomplete (unclosed string or bracket)", error=error)


def _print_error(exc: StudioError) -> None:
    _emit(f"error: {exc.message}", error=True)
    details = exc.details
    if not isinstance(details, Mapping):
        return
    mapping = cast(Mapping[str, object], details)
    panels = mapping.get("panels")
    if isinstance(panels, list):
        for item in cast(list[object], panels):
            if isinstance(item, Mapping):
                panel = cast(Mapping[str, object], item)
                _emit(f"panel {panel.get('title')!r} ({panel.get('id')}):", error=True)
                _print_diagnostics(panel, error=True)
    else:
        _print_diagnostics(mapping, error=True)
    reason = mapping.get("reason")
    if isinstance(reason, str):
        _emit(f"  reason: {reason}", error=True)


def _print_result(result: DeployResult) -> None:
    _emit(result.message)
    _emit(f"revision: {result.revision}")
    _emit(f"file:     {result.target_path}")
    _emit(f"panels:   {result.panel_count}")


# -- commands ------------------------------------------------------------------------------------


def _cmd_serve(args: argparse.Namespace) -> int:
    host = cast(str, args.host)
    port = cast(int, args.port)
    if importlib.util.find_spec("framecraft.api") is None:
        _emit("error: framecraft.api is not available in this checkout yet.", error=True)
        return EXIT_FAILURE
    if not _is_loopback(host):
        _emit(
            f"warning: {host} is not a loopback address. Studio can write into your addon "
            "folder; only bind it to an address you trust.",
            error=True,
        )
    import uvicorn  # lazy: the other commands work without starting a server

    uvicorn.run("framecraft.api:create_app", factory=True, host=host, port=port)
    return EXIT_OK


def _is_loopback(host: str) -> bool:
    if host == "localhost":
        return True
    try:
        return ipaddress.ip_address(host).is_loopback
    except ValueError:
        return False


def _read_source(path: Path) -> str:
    with path.open("rb") as handle:
        raw = handle.read(config.MAX_SOURCE_BYTES + 1)
    if len(raw) > config.MAX_SOURCE_BYTES:
        raise ValueError(f"{path.name} is larger than {config.MAX_SOURCE_BYTES} bytes")
    return raw.decode("utf-8")


def _cmd_validate(args: argparse.Namespace) -> int:
    path = cast(Path, args.file)
    try:
        source = _read_source(path)
    except (OSError, ValueError) as exc:
        _emit(f"error: cannot read {path}: {exc}", error=True)
        return EXIT_FAILURE
    try:
        report: ValidationReportLike = load_validator()(source)
    except Exception as exc:
        _emit(f"error: the Lua validator is not available: {exc}", error=True)
        return EXIT_FAILURE
    details: dict[str, object] = {
        "errors": [dict(error) for error in report.errors],
        "unresolved": list(report.unresolved),
        "incomplete": report.incomplete,
    }
    if report.ok is True:
        _emit(f"{path.name}: valid ({report.node_count} nodes)")
        _print_diagnostics(details, error=False)
        return EXIT_OK
    _emit(f"{path.name}: invalid")
    _print_diagnostics(details, error=False)
    return EXIT_REFUSED


def _print_status(service: DeploymentService) -> None:
    status = service.status()
    target = status.target
    if target is None:
        _emit("target:          not configured (run: framecraft target PATH)")
    else:
        _emit(f"target:          {target.path}")
        _emit(f"                 {'ok' if target.valid else 'not ready'}: {target.message}")
    if status.deployed_revision is None:
        _emit("deployed:        nothing deployed by Studio yet")
    else:
        _emit(f"deployed:        {status.deployed_revision} at {status.deployed_at} (on disk)")
    panels = service.list_panels()
    enabled = sum(1 for panel in panels if panel["enabled"])
    _emit(f"panels:          {len(panels)} saved, {enabled} enabled")
    _emit(f"pending changes: {'yes' if status.pending_changes else 'no'}")
    _emit(f"can roll back:   {'yes' if status.can_rollback else 'no'}")
    _emit(f"library:         {status.library_version}")


def _cmd_status(args: argparse.Namespace) -> int:
    _print_status(_service(args))
    return EXIT_OK


def _cmd_target(args: argparse.Namespace) -> int:
    service = _service(args)
    raw = cast(Path | None, args.path)
    if raw is not None:
        service.set_target(raw.expanduser().absolute())
    check = service.target_check()
    if check is None:
        _emit("No addon folder is configured.")
        candidate = service.candidate_target()
        if candidate is not None:
            _emit(f'To use the default folder, run: framecraft target "{candidate}"')
        else:
            _emit("Run: framecraft target PATH")
        return EXIT_REFUSED
    _emit(f"target: {check.path}")
    _emit(f"{'ok' if check.valid else 'not ready'}: {check.message}")
    return EXIT_OK if check.valid else EXIT_REFUSED


def _example_title(name: str) -> str:
    words = name.replace("-", " ").replace("_", " ").split()
    return " ".join(words).capitalize() or name


def _cmd_deploy_example(args: argparse.Namespace) -> int:
    name = cast(str, args.name)
    directory = cast(Path | None, args.examples_dir) or config.EXAMPLES_DIR
    if _EXAMPLE_NAME.match(name) is None:
        _emit("error: example names use letters, digits, '-' and '_' only.", error=True)
        return EXIT_FAILURE
    path = directory / f"{name}{_EXAMPLE_SUFFIX}"
    try:
        source = _read_source(path)
    except (OSError, ValueError) as exc:
        available = sorted(p.stem for p in directory.glob(f"*{_EXAMPLE_SUFFIX}") if p.is_file())
        _emit(f"error: cannot read example {name!r}: {exc}", error=True)
        _emit(f"available examples: {', '.join(available) or '(none)'}", error=True)
        return EXIT_FAILURE
    service = _service(args)
    service.require_target()  # refuse before saving anything when there is nowhere to deploy
    title = cast(str | None, args.title) or _example_title(name)
    panel = service.upsert_panel(example_panel_id(name), title=title, source=source, enabled=True)
    _emit(f"saved example {name!r} as panel {panel['id']} ({panel['title']})")
    _print_result(service.deploy(service.library_version))
    return EXIT_OK


def _cmd_deploy(args: argparse.Namespace) -> int:
    service = _service(args)
    _print_result(service.deploy(service.library_version))
    return EXIT_OK


def _cmd_gamedata(args: argparse.Namespace) -> int:
    from framecraft import gamedata

    csv_dir = cast(Path, args.csv_dir)
    data_dir = cast(Path | None, args.data_dir)
    out = (data_dir or config.data_dir()) / gamedata.FILE_NAME
    for name in ("ItemSparse.csv", "SpellName.csv"):
        if not (csv_dir / name).is_file():
            _emit(f"error: {csv_dir / name} not found (see README, Game names)", error=True)
            return EXIT_FAILURE
    data = gamedata.build(csv_dir, out, cast(str, args.build))
    _emit(f"wrote {out}: {len(data.items)} item names, {len(data.spells)} spell names")
    return EXIT_OK


def _cmd_rollback(args: argparse.Namespace) -> int:
    _print_result(_service(args).rollback())
    return EXIT_OK


def _service(args: argparse.Namespace) -> DeploymentService:
    return build_service(cast(Path | None, args.data_dir))


# -- entry point ---------------------------------------------------------------------------------


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="framecraft",
        description="FrameCraft Studio: generate, validate and deploy OpenUI panels for WoW.",
    )
    parser.add_argument(
        "--data-dir",
        type=Path,
        default=None,
        help=f"Studio data directory (default: ${config.ENV_DATA_DIR} or <repo>/.framecraft)",
    )
    commands = parser.add_subparsers(dest="command", required=True, metavar="COMMAND")

    serve = commands.add_parser("serve", help="run Studio on localhost")
    serve.add_argument("--host", default=config.DEFAULT_HOST)
    serve.add_argument("--port", type=int, default=config.DEFAULT_PORT)
    serve.set_defaults(handler=_cmd_serve)

    validate = commands.add_parser("validate", help="validate an OpenUI Lang file")
    validate.add_argument("file", type=Path)
    validate.set_defaults(handler=_cmd_validate)

    target = commands.add_parser("target", help="show or set the installed FrameCraft addon folder")
    target.add_argument("path", type=Path, nargs="?", default=None)
    target.set_defaults(handler=_cmd_target)

    example = commands.add_parser(
        "deploy-example", help="save a checked-in example as an enabled panel and deploy"
    )
    example.add_argument("name", help="file name in examples/ without .oui")
    example.add_argument("--title", default=None, help="panel title (default: from the name)")
    example.add_argument("--examples-dir", type=Path, default=None, help=argparse.SUPPRESS)
    example.set_defaults(handler=_cmd_deploy_example)

    deploy = commands.add_parser("deploy", help="write all enabled panels to Generated.lua")
    deploy.set_defaults(handler=_cmd_deploy)

    rollback = commands.add_parser("rollback", help="restore the previous deployment")
    rollback.set_defaults(handler=_cmd_rollback)

    status = commands.add_parser("status", help="show the target, deployed revision and panels")
    status.set_defaults(handler=_cmd_status)

    names = commands.add_parser(
        "gamedata", help="build the game-names file from the client's ItemSparse/SpellName CSVs"
    )
    names.add_argument("csv_dir", type=Path, help="folder with ItemSparse.csv and SpellName.csv")
    names.add_argument("--build", default="", help="client build the CSVs came from")
    names.set_defaults(handler=_cmd_gamedata)
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    """Entry point of the ``framecraft`` console script. Returns the process exit code."""
    args = _parser().parse_args(argv)
    handler = cast(Callable[[argparse.Namespace], int], args.handler)
    try:
        return handler(args)
    except ValidatorUnavailableError as exc:
        _print_error(exc)
        return EXIT_FAILURE
    except StudioError as exc:
        _print_error(exc)
        return EXIT_REFUSED


if __name__ == "__main__":
    raise SystemExit(main())
