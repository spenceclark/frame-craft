"""Fixture checks this runtime does not pass, each with a reason.

The conformance runner collects every case folder of ``vendor/openui-spec/fixtures/1.0``. A check
only leaves the "must pass" set by being listed here, so nothing is dropped silently:

- ``XFAIL`` holds level 1 (program) checks that are expected to fail. They still run, and an
  unexpected pass fails the suite (strict), so the list cannot go stale.
- ``INTERACTIONS_SKIP`` holds level 2 checks (a case with ``interactions.json``) that are skipped,
  each with the reason. It is empty: every interaction case runs through ``OpenUI.mount``
  (lua/openui/interact.lua) on every Lua version, and ``test_every_interaction_case_runs`` fails
  if an entry is added without also changing the level 2 claim in docs/conformance.md.

Keys are ``"<area>/<case>"``.
"""

from __future__ import annotations

from typing import Final

XFAIL: Final[dict[str, str]] = {}

INTERACTIONS_SKIP: Final[dict[str, str]] = {}
