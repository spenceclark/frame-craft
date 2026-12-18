"""Makes ``scripts/`` importable as the namespace package ``scripts`` for the addon tests."""

from __future__ import annotations

import sys

from framecraft import config

_ROOT = str(config.REPO_ROOT)
if _ROOT not in sys.path:
    sys.path.insert(0, _ROOT)
