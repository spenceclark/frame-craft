"""Every checked-in example validates and renders with the real Lua runtime."""

from __future__ import annotations

from pathlib import Path

import pytest

from framecraft import config
from framecraft.luart import LuaHost
from framecraft.validate import ValidationReport, run_validator, validate_source

EXAMPLES = sorted(config.EXAMPLES_DIR.glob("*.oui"))


def _validate(source: str) -> ValidationReport:
    """No skipping: a missing or crashing runtime must show up as a failure."""
    return validate_source(source)


def test_examples_exist() -> None:
    assert {path.stem for path in EXAMPLES} >= {"gathering", "character", "checklist"}


@pytest.mark.parametrize("path", EXAMPLES, ids=lambda p: p.stem)
def test_example_is_valid(path: Path) -> None:
    report = _validate(path.read_text(encoding="utf-8"))
    assert report.errors == []
    assert report.unresolved == []
    assert report.orphans == []
    assert report.ok
    assert report.node_count > 0


@pytest.mark.parametrize("path", EXAMPLES, ids=lambda p: p.stem)
def test_example_renders_without_errors(path: Path) -> None:
    source = path.read_text(encoding="utf-8")
    _validate(source)
    host = LuaHost("5.1", ("openui", "library", "framecraft", "testing"))
    run = host.function(
        """function(ns, source)
            local toolkit = ns.Testing.MockToolkit.new()
            local errors = {}
            local panel = ns.FrameCraft.Renderer.new({
                panelId = "example", toolkit = toolkit, data = ns.Testing.MockData.new({}),
                store = {}, onError = function(m) errors[#errors + 1] = m end,
            })
            panel:setSource(source)
            toolkit:frame()
            return toolkit:count(), #errors, toolkit.roots[1] and toolkit.roots[1].height or 0
        end"""
    )
    widgets, errors, height = run(host.ns, source)
    assert errors == 0
    assert widgets > 0
    assert height > 0


@pytest.mark.parametrize(
    ("source", "code"),
    [
        ("", "parse-failed"),
        ("root = Panel(", None),
        ('root = Panel("x", [missing])', None),
        ('root = Panel("x", [a])\na = Nope()', "unknown-component"),
        ('root = Panel("x", [a])\na = Text("hi", 12, "not-a-colour")', "type-mismatch"),
        ('root = Panel("x", [a])\na = ProgressBar("Ore", 3)', "missing-required"),
        ("x" * (config.MAX_SOURCE_BYTES + 1), "limit-exceeded"),
    ],
    ids=["empty", "incomplete", "unresolved", "unknown", "bad-colour", "missing-arg", "too-big"],
)
def test_invalid_sources_are_rejected(source: str, code: str | None) -> None:
    report = _validate(source)
    assert not report.ok
    if code is not None:
        assert code in {str(error.get("code")) for error in report.errors}


def test_subprocess_validator_matches_in_process() -> None:
    source = EXAMPLES[0].read_text(encoding="utf-8")
    expected = _validate(source)
    assert run_validator(source, timeout=30.0) == expected
    bad = run_validator('root = Panel("x", [a])\na = Nope()', timeout=30.0)
    assert not bad.ok
