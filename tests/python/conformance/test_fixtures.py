"""OpenUI Lang 1.0 conformance: every upstream fixture, on every Lua version.

One pytest case per fixture folder per Lua version for the level 1 (program) check, plus one case
per ``interactions.json`` per Lua version for the level 2 (interaction) check. See ``known_gaps.py``
for anything that does not have to pass.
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
    compare_interactions,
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
    params: list[object] = []
    for case in CASES:
        if not case.has_interactions:
            continue
        reason = INTERACTIONS_SKIP.get(case.id)
        marks = [pytest.mark.skip(reason=reason)] if reason is not None else []
        for version in VERSIONS:
            params.append(pytest.param(case, version, id=f"{case.id}[{version}]", marks=marks))
    return params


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


def test_interaction_skip_list_names_interaction_cases() -> None:
    """A skipped level 2 check must name a real case that has interactions.json."""
    assert set(INTERACTIONS_SKIP) <= {case.id for case in CASES if case.has_interactions}


def test_every_interaction_case_runs() -> None:
    """Level 2 is claimed: no interaction case is skipped (see docs/conformance.md)."""
    assert not INTERACTIONS_SKIP
    assert sum(case.has_interactions for case in CASES) == 12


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
    """Level 2: interactions.json replayed against the mounted program (OpenUI.mount)."""
    spec = cast(dict[str, Json], case.json("interactions.json"))
    steps = cast(list[Json], spec["interactions"])
    expected = cast(dict[str, Json], spec["expected"])
    actual = runtime(version).interact(case.text("input.oui"), steps)
    problems = compare_interactions(actual, expected)
    # Mounting changes nothing level 1 sees: the mounted program still matches expected.json.
    summary = cast(dict[str, Json], actual["summary"])
    problems.extend(f"mounted: {problem}" for problem in compare(summary, _expected(case)))
    assert not problems, "\n".join(problems)
