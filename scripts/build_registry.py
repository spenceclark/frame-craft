"""Regenerate everything derived from library/library-spec.json.

    uv run python scripts/build_registry.py          # rewrite derived files
    uv run python scripts/build_registry.py --check  # exit 1 when something is stale

Derived outputs:
- the ``components`` section of the LibrarySpec itself (signatures rebuilt from the schema)
- ``lua/generated/Library.lua`` (``ns.FrameCraftLibrary``, the normalized library table)
"""

from __future__ import annotations

import argparse
import json
import sys
from collections.abc import Sequence
from pathlib import Path

from framecraft import config, registry


def render_spec(path: Path) -> str:
    spec = registry.load_spec(path)
    spec["components"] = registry.derive_components(spec)
    return json.dumps(spec, indent=2, ensure_ascii=False) + "\n"


def outputs(spec_path: Path, lua_path: Path) -> dict[Path, str]:
    spec_text = render_spec(spec_path)
    spec = json.loads(spec_text)
    return {spec_path: spec_text, lua_path: registry.render_lua_module(spec)}


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="only report stale files")
    args = parser.parse_args(argv)
    check: bool = args.check
    stale: list[Path] = []
    for path, text in outputs(config.LIBRARY_SPEC_PATH, config.GENERATED_LIBRARY_LUA).items():
        current = path.read_text(encoding="utf-8") if path.is_file() else None
        if current == text:
            continue
        stale.append(path)
        if not check:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding="utf-8", newline="\n")
            print(f"wrote {path.relative_to(config.REPO_ROOT)}")
    if check and stale:
        for path in stale:
            print(f"stale: {path.relative_to(config.REPO_ROOT)}", file=sys.stderr)
        print("run: uv run python scripts/build_registry.py", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
