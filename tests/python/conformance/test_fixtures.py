"""OpenUI Lang 1.0 conformance: every upstream fixture, on every Lua version.

One pytest case per fixture folder per Lua version for the level 1 (program) check, plus one
explicitly skipped case per ``interactions.json`` (level 2). See ``known_gaps.py``.
"""

from __future__ import annotations

from typing import cast

import pytest
from conformance_support import (
    AREAS,
    VERSIONS,
    Case,
    compare,
    compare_error_objects,
    discover,
    runtime,
)
from known_gaps import INTERACTIONS_SKIP, XFAIL

from framecraft.luart import Json, LuaVersion

CASES = discover()


def _program_params() -> list[object]:
    params: list[object] = []
    for case in CASES:
        for version in VERSIONS:
            marks: list[pytest.MarkDecorator] = []
            reason = XFAIL.get(case.id)
            if reason is not None:
                marks.append(pytest.mark.xfail(reason=reason, strict=True))
            params.append(pytest.param(case, version, id=f"{case.id}[{version}]", marks=marks))
    return params


def _interaction_params() -> list[object]:
    return [
        pytest.param(case, version, id=f"{case.id}[{version}]")
        for case in CASES
        if case.has_interactions
        for version in VERSIONS
    ]


def _expected(case: Case) -> dict[str, Json]:
    return cast(dict[str, Json], case.json("expected.json"))


def _check_validation(case: Case, version: LuaVersion) -> list[str]:
    rt = runtime(version)
    problems: list[str] = []
    for index, entry in enumerate(case.json("validation.json")["cases"]):
        valid = rt.validate_rules(entry["rules"], entry["value"])
        if valid != entry["valid"]:
            problems.append(f"validation case {index} {entry!r}: got valid={valid}")
    return problems


def _check_program(case: Case, version: LuaVersion) -> list[str]:
    rt = runtime(version)
    expected = _expected(case)
    kind = case.kind
    problems: list[str] = []

    if kind == "streaming":
        chunks = cast(list[str], case.json("chunks.json"))
        streamed = rt.stream(chunks)
        for problem in compare(rt.summarize(streamed), expected):
            problems.append(f"streamed: {problem}")
        result = rt.parse("".join(chunks))
        for problem in compare(rt.summarize(result), expected):
            problems.append(f"batch: {problem}")
    else:
        source = case.text("input.oui")
        if kind == "editing":
            source = rt.merge(source, case.text("patch.oui"))
        result = rt.parse(source)
        problems.extend(compare(rt.summarize(result), expected))

    if "errorObjects" in expected:
        wanted = cast(list[dict[str, Json]], expected["errorObjects"])
        problems.extend(compare_error_objects(rt.error_objects(result), wanted))

    if case.is_roundtrip:
        text = rt.serialize(result)
        again = rt.summarize(rt.parse(text))
        if again.get("root") != expected.get("root"):
            problems.append(
                f"roundtrip: serialized text does not parse back to the same root:\n{text}"
            )
    return problems


def test_every_area_has_cases() -> None:
    assert {case.area for case in CASES} == set(AREAS)
    assert len(CASES) >= 50


def test_known_gaps_name_real_cases() -> None:
    ids = {case.id for case in CASES}
    assert set(XFAIL) <= ids


def test_interaction_skip_list_matches_the_fixtures() -> None:
    """Every case with interactions.json is listed with a reason, and nothing else is."""
    assert set(INTERACTIONS_SKIP) == {case.id for case in CASES if case.has_interactions}


@pytest.mark.parametrize(("case", "version"), _program_params())
def test_program(case: Case, version: LuaVersion) -> None:
    """Level 1: the canonical summary equals expected.json."""
    if case.kind == "validation":
        problems = _check_validation(case, version)
    else:
        problems = _check_program(case, version)
    assert not problems, "\n".join(problems)


@pytest.mark.parametrize(("case", "version"), _interaction_params())
def test_interactions(case: Case, version: LuaVersion) -> None:
    """Level 2: replaying interactions.json. Out of scope for this runtime."""
    assert version in VERSIONS
    pytest.skip(INTERACTIONS_SKIP.get(case.id, "level 2 interaction check, not listed"))
