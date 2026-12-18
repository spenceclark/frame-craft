"""Fixture checks this runtime does not pass, each with a reason.

The conformance runner collects every case folder of ``vendor/openui-spec/fixtures/1.0``. A check
only leaves the "must pass" set by being listed here, so nothing is dropped silently:

- ``XFAIL`` holds level 1 (program) checks that are expected to fail. They still run, and an
  unexpected pass fails the suite (strict), so the list cannot go stale.
- ``INTERACTIONS_SKIP`` lists every level 2 check (a case with ``interactions.json``) and why it
  is skipped. Level 2 needs a renderer that runs actions, tools and form input; the runtime under
  test is a parser and evaluator (fixtures README, "Testing your implementation": a parser can
  stop at level 1). The runner fails when this list and the fixture folders disagree, so a new
  upstream interaction case cannot be skipped without an entry here.

Keys are ``"<area>/<case>"``.
"""

from __future__ import annotations

from typing import Final

XFAIL: Final[dict[str, str]] = {}

_NO_ACTIONS: Final = (
    "level 2: needs a renderer that runs action plans and sends events; "
    "lua/openui only evaluates the plan"
)
_NO_TOOLS: Final = (
    "level 2: needs a tool runner for Query and Mutation; lua/openui never runs queries, "
    "mutations or tools"
)
_NO_FORMS: Final = (
    "level 2: needs form inputs that write state on typing; lua/openui has no input handling"
)

INTERACTIONS_SKIP: Final[dict[str, str]] = {
    "actions/001-several-actions": _NO_ACTIONS,
    "actions/002-one-action": _NO_ACTIONS,
    "actions/003-event-context-any-value": _NO_ACTIONS,
    "actions/004-event-form-state-per-action": _NO_FORMS,
    "actions/006-query-rerun-on-state": _NO_TOOLS,
    "actions/007-mutation-run": _NO_TOOLS,
    "actions/008-tool-not-found-stops-plan": _NO_TOOLS,
    "actions/009-custom-action": _NO_ACTIONS,
    "actions/010-one-action-by-reference": _NO_ACTIONS,
    "state/002-binding-two-way": _NO_FORMS,
    "state/003-form-scope": _NO_FORMS,
    "state/004-form-page-level": _NO_FORMS,
}
