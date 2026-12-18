"""The game's own item and spell names, for naming things right in generated panels.

Built once from the client's data tables (``ItemSparse``, ``Item``, ``SpellName``,
``SpellMisc``) exported to CSV from the player's own install, so the ids and spellings match
the client the panels run on (README, "Game names"). The compact result lives in the data
directory as ``gamedata.json.gz`` and never enters the repository.

At generation time ``GameData.mentions(request)`` finds the item and spell names a request
mentions and the user turn carries them as a ``<game_names>`` data block: the model then writes
the game's exact spelling (and, for items, can see the id) instead of guessing.
"""

from __future__ import annotations

import csv
import gzip
import json
import logging
import re
from dataclasses import dataclass, field
from pathlib import Path
from typing import Final

from . import config

logger = logging.getLogger(__name__)

__all__ = ["GameData", "Mention", "build", "default_path", "load", "load_default"]

FILE_NAME: Final = "gamedata.json.gz"
FORMAT: Final = 1
MAX_MENTIONS: Final = 12
MAX_WORDS: Final = 6
# A one-word item name matches only when it is at least this long ("runecloth"); a one-word
# spell name only when the request capitalizes it ("Fireball"), so ordinary words such as
# "cooldown" or "gathering" in a request do not turn into spells.
MIN_SINGLE_ITEM: Final = 7
# Rows the client keeps but players never see.
_JUNK: Final = re.compile(
    r"^(deprecated|test|tests|zzold|zz|unused|monster -|\[ph\])\b|\((old|test|deprecated)\)",
    re.IGNORECASE,
)
_WORD: Final = re.compile(r"[a-z0-9]+")


def normalize(text: str) -> str:
    """Lower case words only: "Heavy Mageweave Bandage" and "heavy mageweave bandage!" agree."""
    return " ".join(_WORD.findall(text.lower().replace("'", "")))


def _capitalized(text: str) -> set[str]:
    """Words capitalized mid-sentence (a sentence's first word is capitalized anyway)."""
    out: set[str] = set()
    for match in re.finditer(r"\b[A-Z][a-z]+\b", text):
        before = text[: match.start()].rstrip()
        if before and before[-1] not in ".!?:;\n":
            out.add(match.group(0).lower())
    return out


@dataclass(frozen=True)
class Mention:
    kind: str  # "item" or "spell"
    name: str  # the game's exact spelling
    ids: tuple[int, ...]  # lowest first; items: the id to use, spells: every rank


Table = dict[str, tuple[str, tuple[int, ...]]]  # normalized name -> (exact name, ids)


def _empty() -> Table:
    return {}


@dataclass
class GameData:
    build: str = ""
    items: Table = field(default_factory=_empty)
    spells: Table = field(default_factory=_empty)
    _compacts: dict[int, dict[str, str]] = field(
        default_factory=lambda: {}, repr=False, compare=False
    )

    def mentions(self, text: str, limit: int = MAX_MENTIONS) -> list[Mention]:
        """Item and spell names in ``text``, longest first, without overlaps."""
        words = normalize(text).split()
        capitalized = _capitalized(text)
        taken = [False] * len(words)
        found: list[Mention] = []
        seen: set[tuple[str, str]] = set()
        for size in range(min(MAX_WORDS, len(words)), 0, -1):
            for start in range(len(words) - size + 1):
                if any(taken[start : start + size]):
                    continue
                phrase = " ".join(words[start : start + size])
                hits = self._lookup(phrase, size, capitalized)
                if not hits:
                    continue
                for hit in hits:
                    key = (hit.kind, hit.name)
                    if key not in seen:
                        seen.add(key)
                        found.append(hit)
                for i in range(start, start + size):
                    taken[i] = True
        return found[:limit]

    def _compact(self, table: Table) -> dict[str, str]:
        """Names without spaces ("mage weave" finds "Mageweave"), built on first use."""
        found = self._compacts.get(id(table))
        if found is not None:
            return found
        cache: dict[str, str] = {}
        for key in table:
            cache.setdefault(key.replace(" ", ""), key)
        self._compacts[id(table)] = cache
        return cache

    def _get(self, table: Table, candidate: str) -> tuple[str, tuple[int, ...]] | None:
        hit = table.get(candidate)
        if hit is None and " " in candidate:
            key = self._compact(table).get(candidate.replace(" ", ""))
            hit = table.get(key) if key else None
        return hit

    def _lookup(self, phrase: str, size: int, capitalized: set[str]) -> list[Mention]:
        candidates = [phrase]
        if phrase.endswith("s") and len(phrase) > 3:  # "bandages" -> "bandage"
            candidates.append(phrase[:-1])
        if phrase.endswith("es") and len(phrase) > 4:  # "potatoes" -> "potato"
            candidates.append(phrase[:-2])
        out: list[Mention] = []
        for candidate in candidates:
            item = self._get(self.items, candidate)
            if item and (size > 1 or len(candidate) >= MIN_SINGLE_ITEM):
                out.append(Mention("item", item[0], item[1]))
            spell = self._get(self.spells, candidate)
            # An item's use effect is a spell of the same name: the item is what was meant.
            if spell and not item and (size > 1 or phrase in capitalized):
                out.append(Mention("spell", spell[0], spell[1]))
            if out:
                break
        return out

    def block(self, text: str) -> str | None:
        """The ``<game_names>`` lines for a request, or None when it names nothing known."""
        lines: list[str] = []
        for hit in self.mentions(text):
            if hit.kind == "item":
                lines.append(f"- {hit.name}: item {hit.ids[0]}")
            else:
                lines.append(f"- {hit.name}: spell")
        return "\n".join(lines) if lines else None


# -- building from the client's CSV exports -------------------------------------------------


def _rows(path: Path) -> list[dict[str, str]]:
    with path.open(encoding="utf-8", newline="") as handle:
        return list(csv.DictReader(handle))


def _index(pairs: list[tuple[int, str]]) -> dict[str, tuple[str, tuple[int, ...]]]:
    grouped: dict[str, tuple[str, list[int]]] = {}
    for ident, name in sorted(pairs):
        name = name.strip()
        if not name or _JUNK.search(name):
            continue
        key = normalize(name)
        if not key:
            continue
        if key in grouped:
            grouped[key][1].append(ident)
        else:
            grouped[key] = (name, [ident])
    return {key: (name, tuple(ids)) for key, (name, ids) in grouped.items()}


def build(csv_dir: Path, out_path: Path, build_name: str = "") -> GameData:
    """Read ItemSparse.csv and SpellName.csv from ``csv_dir`` and write the compact file."""
    items = [
        (int(row["ID"]), row.get("Display_lang", ""))
        for row in _rows(csv_dir / "ItemSparse.csv")
        if row.get("ID", "").isdigit()
    ]
    spells = [
        (int(row["ID"]), row.get("Name_lang", ""))
        for row in _rows(csv_dir / "SpellName.csv")
        if row.get("ID", "").isdigit()
    ]
    data = GameData(build=build_name, items=_index(items), spells=_index(spells))
    payload = {
        "format": FORMAT,
        "build": data.build,
        "items": {key: [name, list(ids)] for key, (name, ids) in data.items.items()},
        "spells": {key: [name, list(ids)] for key, (name, ids) in data.spells.items()},
    }
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with gzip.open(out_path, "wt", encoding="utf-8") as handle:
        json.dump(payload, handle, separators=(",", ":"))
    return data


def load(path: Path) -> GameData | None:
    """The compact file, or None when it is missing or unreadable (generation goes on)."""
    if not path.is_file():
        return None
    try:
        with gzip.open(path, "rt", encoding="utf-8") as handle:
            payload = json.load(handle)
        if payload.get("format") != FORMAT:
            return None

        def table(raw: dict[str, list[object]]) -> dict[str, tuple[str, tuple[int, ...]]]:
            out: dict[str, tuple[str, tuple[int, ...]]] = {}
            for key, (name, ids) in raw.items():
                out[key] = (str(name), tuple(int(i) for i in ids))  # type: ignore[union-attr]
            return out

        return GameData(
            build=str(payload.get("build", "")),
            items=table(payload["items"]),
            spells=table(payload["spells"]),
        )
    except (OSError, ValueError, KeyError, TypeError) as exc:
        logger.warning("game names not loaded (%s)", type(exc).__name__)
        return None


def default_path() -> Path:
    return config.data_dir() / FILE_NAME


def load_default() -> GameData | None:
    return load(default_path())
