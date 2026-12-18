"""The local panel library: records, bounds, atomic writes and corrupt-file recovery."""

from __future__ import annotations

import json
import os
import uuid
from pathlib import Path

import pytest
from deploy_testkit import GOOD_SOURCE, OTHER_SOURCE, TickingClock

from framecraft import config
from framecraft.panels import (
    MAX_PROMPT_CHARS,
    DeployedPanel,
    InvalidPanelError,
    Panel,
    PanelLimitError,
    PanelNotFoundError,
    PanelStore,
    StoreBusyError,
    StoreWriteError,
    example_panel_id,
    panel_status,
)


@pytest.fixture
def store(data_dir: Path) -> PanelStore:
    return PanelStore(data_dir, clock=TickingClock(), lock_timeout=1.0)


def test_create_assigns_uuid_and_utc_timestamps(store: PanelStore) -> None:
    panel = store.create("Gathering", GOOD_SOURCE)
    assert str(uuid.UUID(panel.id)) == panel.id
    assert panel.enabled is True
    assert panel.created_at == panel.updated_at == "2026-12-18T14:15:00Z"
    assert store.list_panels() == [panel]
    assert store.get(panel.id) == panel


def test_store_survives_a_new_instance_and_keeps_creation_order(
    store: PanelStore, data_dir: Path
) -> None:
    first = store.create("One", GOOD_SOURCE)
    second = store.create("Two", OTHER_SOURCE, enabled=False)
    reopened = PanelStore(data_dir)
    assert reopened.list_panels() == [first, second]
    stored = json.loads((data_dir / "panels.json").read_text("ascii"))
    assert stored["version"] == 1
    assert [record["id"] for record in stored["panels"]] == [first.id, second.id]


def test_update_changes_only_given_fields_and_bumps_updated_at(store: PanelStore) -> None:
    panel = store.create("Gathering", GOOD_SOURCE)
    renamed = store.update(panel.id, title="Mining")
    assert (renamed.title, renamed.source, renamed.enabled) == ("Mining", GOOD_SOURCE, True)
    assert renamed.created_at == panel.created_at
    assert renamed.updated_at > panel.updated_at
    disabled = store.update(panel.id, enabled=False)
    assert disabled.enabled is False and disabled.title == "Mining"
    unchanged = store.update(panel.id, title="Mining", enabled=False)
    assert unchanged == disabled


def test_description_round_trips_and_follows_updates(store: PanelStore, data_dir: Path) -> None:
    panel = store.create("Herbs", GOOD_SOURCE, prompt="  Show my herbs\nwith bars  ")
    assert panel.prompt == "Show my herbs\nwith bars"
    assert PanelStore(data_dir).get(panel.id).prompt == "Show my herbs\nwith bars"
    stored = json.loads((data_dir / "panels.json").read_text("ascii"))
    assert stored["version"] == 1
    assert stored["panels"][0]["prompt"] == "Show my herbs\nwith bars"

    assert store.update(panel.id, title="Herbalism").prompt == panel.prompt
    reworded = store.update(panel.id, prompt="Herbs and ore")
    assert reworded.prompt == "Herbs and ore" and reworded.updated_at > panel.updated_at
    assert store.duplicate(panel.id).prompt == "Herbs and ore"
    assert store.create("Plain", GOOD_SOURCE).prompt == ""

    kept = store.upsert(panel.id, title="Herbalism", source=OTHER_SOURCE)
    assert kept.prompt == "Herbs and ore"
    assert store.upsert(panel.id, title="H", source=OTHER_SOURCE, prompt="").prompt == ""

    with pytest.raises(InvalidPanelError):
        store.create("Long", GOOD_SOURCE, prompt="x" * (MAX_PROMPT_CHARS + 1))
    with pytest.raises(InvalidPanelError):
        store.update(panel.id, prompt="x" * (MAX_PROMPT_CHARS + 1))


def test_description_does_not_mark_a_deployed_panel_modified(store: PanelStore) -> None:
    panel = store.create("Herbs", GOOD_SOURCE, prompt="first")
    deployed = {panel.id: DeployedPanel(panel.id, panel.title, panel.source)}
    assert panel_status(store.update(panel.id, prompt="second"), deployed) == "deployed"


def test_library_saved_before_descriptions_existed_still_loads(data_dir: Path) -> None:
    old = {
        "version": 1,
        "panels": [
            {
                "id": "6b1f0f52-8b0c-4d0e-9a53-2f7c1f3b6a10",
                "title": "Old",
                "source": GOOD_SOURCE,
                "enabled": True,
                "created_at": "2026-12-18T10:00:00Z",
                "updated_at": "2026-12-18T10:00:00Z",
            },
            {
                "id": "6b1f0f52-8b0c-4d0e-9a53-2f7c1f3b6a11",
                "title": "Odd",
                "source": GOOD_SOURCE,
                "enabled": False,
                "created_at": "2026-12-18T10:00:00Z",
                "updated_at": "2026-12-18T10:00:00Z",
                "prompt": 42,
            },
        ],
    }
    path = data_dir / "panels.json"
    data_dir.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(old), "ascii")
    panels = PanelStore(data_dir).list_panels()
    assert [(p.title, p.prompt) for p in panels] == [("Old", ""), ("Odd", "")]
    assert path.exists()
    assert list(data_dir.glob("panels.json.corrupt-*")) == []


def test_delete_and_unknown_ids(store: PanelStore) -> None:
    panel = store.create("Gathering", GOOD_SOURCE)
    store.delete(panel.id)
    assert store.list_panels() == []
    for call in (
        lambda: store.get(panel.id),
        lambda: store.delete(panel.id),
        lambda: store.update(panel.id, title="x"),
        lambda: store.duplicate(panel.id),
        lambda: store.get("../../etc/passwd"),
    ):
        with pytest.raises(PanelNotFoundError):
            call()


def test_duplicate_gets_a_new_id_and_starts_disabled(store: PanelStore) -> None:
    panel = store.create("T" * config.MAX_TITLE_CHARS, GOOD_SOURCE)
    copy = store.duplicate(panel.id)
    assert copy.id != panel.id
    assert copy.source == panel.source
    assert copy.enabled is False
    assert copy.title.endswith(" copy") and len(copy.title) == config.MAX_TITLE_CHARS
    assert [p.id for p in store.list_panels()] == [panel.id, copy.id]


def test_upsert_keeps_a_stable_id(store: PanelStore) -> None:
    panel_id = example_panel_id("gathering")
    assert panel_id == example_panel_id("gathering") != example_panel_id("checklist")
    created = store.upsert(panel_id, title="Gathering", source=GOOD_SOURCE)
    updated = store.upsert(panel_id, title="Gathering", source=OTHER_SOURCE)
    assert created.id == updated.id == panel_id
    assert updated.created_at == created.created_at
    assert [p.source for p in store.list_panels()] == [OTHER_SOURCE]


def test_panel_limit(store: PanelStore) -> None:
    for index in range(config.MAX_PANELS):
        store.create(f"Panel {index}", GOOD_SOURCE)
    first = store.list_panels()[0]
    with pytest.raises(PanelLimitError):
        store.create("One too many", GOOD_SOURCE)
    with pytest.raises(PanelLimitError):
        store.duplicate(first.id)
    with pytest.raises(PanelLimitError):
        store.upsert(example_panel_id("extra"), title="Extra", source=GOOD_SOURCE)
    assert len(store.list_panels()) == config.MAX_PANELS
    store.delete(first.id)
    store.create("Fits again", GOOD_SOURCE)


@pytest.mark.parametrize(
    "title",
    ["", "   ", "x" * (config.MAX_TITLE_CHARS + 1), "nul\x00", "line\nbreak", "cr\rlf", "\x1b[0m"],
)
def test_bad_titles_are_rejected(store: PanelStore, title: str) -> None:
    with pytest.raises(InvalidPanelError):
        store.create(title, GOOD_SOURCE)
    assert store.list_panels() == []


def test_title_is_trimmed_and_may_use_unicode(store: PanelStore) -> None:
    title = '  ]] "quoted" \\ \U0001f9d9\u200d\u2642\ufe0f \u00e9  '
    assert store.create(title, GOOD_SOURCE).title == title.strip()


def test_source_bounds(store: PanelStore) -> None:
    exact = "a" * config.MAX_SOURCE_BYTES
    assert store.create("Exact", exact).source == exact
    for bad in ("a" * (config.MAX_SOURCE_BYTES + 1), "\u00e9" * (config.MAX_SOURCE_BYTES // 2 + 1)):
        with pytest.raises(InvalidPanelError):
            store.create("Too big", bad)
    with pytest.raises(InvalidPanelError):
        store.create("Empty", " \n ")
    with pytest.raises(InvalidPanelError):
        store.create("Surrogate", "root = Text('\ud800')")
    assert len(store.list_panels()) == 1


def test_source_is_stored_byte_for_byte(store: PanelStore, data_dir: Path) -> None:
    source = "a = \"]]\"\r\nb = '\\'\x00\t\U0001f525 -- os.exit()\r"
    panel = store.create("Raw", source)
    assert PanelStore(data_dir).get(panel.id).source == source
    assert (data_dir / "panels.json").read_bytes().isascii()


def test_explicit_ids_must_be_canonical_uuids(store: PanelStore) -> None:
    for bad in ("gathering", "../x", "6F1F0F52-8B0C-5D0E-9A53-2F7C1F3B6A10", ""):
        with pytest.raises(InvalidPanelError):
            store.create("Bad id", GOOD_SOURCE, panel_id=bad)
    good = str(uuid.uuid4())
    assert store.create("Good id", GOOD_SOURCE, panel_id=good).id == good
    with pytest.raises(InvalidPanelError):
        store.create("Same id", GOOD_SOURCE, panel_id=good)


@pytest.mark.parametrize(
    "content",
    [
        b"{ this is not json",
        b"\xff\xfe\x00garbage",
        b"[]",
        b'{"version": 99, "panels": []}',
        b'{"version": 1, "panels": [{"id": "not-a-uuid"}]}',
        b'{"version": 1, "panels": "nope"}',
        b"",
    ],
)
def test_corrupt_store_is_quarantined_not_fatal(
    store: PanelStore, data_dir: Path, content: bytes
) -> None:
    data_dir.mkdir(parents=True)
    (data_dir / "panels.json").write_bytes(content)
    assert store.list_panels() == []
    quarantined = [p for p in data_dir.iterdir() if p.name.startswith("panels.json.corrupt-")]
    assert len(quarantined) == 1
    assert quarantined[0].read_bytes() == content
    assert not (data_dir / "panels.json").exists()
    # The library works again straight away.
    panel = store.create("Fresh", GOOD_SOURCE)
    assert store.list_panels() == [panel]


def test_record_with_unencodable_text_counts_as_corrupt(store: PanelStore, data_dir: Path) -> None:
    record = {
        "id": str(uuid.uuid4()),
        "title": "ok",
        "source": "\ud800",
        "enabled": True,
        "created_at": "2026-12-18T14:15:00Z",
        "updated_at": "2026-12-18T14:15:00Z",
    }
    data_dir.mkdir(parents=True)
    (data_dir / "panels.json").write_text(json.dumps({"version": 1, "panels": [record]}), "ascii")
    assert store.list_panels() == []
    assert any(p.name.startswith("panels.json.corrupt-") for p in data_dir.iterdir())


def test_failed_write_keeps_the_previous_store_and_leaves_no_temp_file(
    store: PanelStore, data_dir: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    panel = store.create("Gathering", GOOD_SOURCE)
    before = (data_dir / "panels.json").read_bytes()

    def refuse(src: str | Path, dst: str | Path) -> None:
        raise OSError("disk says no")

    with monkeypatch.context() as patched:
        patched.setattr(os, "replace", refuse)
        with pytest.raises(StoreWriteError, match="could not save"):
            store.create("Second", OTHER_SOURCE)
    assert (data_dir / "panels.json").read_bytes() == before
    assert [p.name for p in data_dir.iterdir() if p.name.endswith(".tmp")] == []
    assert store.list_panels() == [panel]


def test_busy_store_times_out_cleanly(data_dir: Path) -> None:
    from filelock import FileLock

    store = PanelStore(data_dir, lock_timeout=0.05)
    data_dir.mkdir(parents=True)
    with FileLock(str(data_dir / "panels.lock")), pytest.raises(StoreBusyError):
        store.create("Blocked", GOOD_SOURCE)
    assert store.list_panels() == []


def test_status_against_the_deployed_manifest() -> None:
    stamp = "2026-12-18T14:15:00Z"
    panel = Panel(str(uuid.uuid4()), "Gathering", GOOD_SOURCE, True, stamp, stamp)
    same = DeployedPanel(panel.id, panel.title, panel.source)
    assert panel_status(panel, {}) == "draft"
    assert panel_status(panel, {panel.id: same}) == "deployed"
    assert (
        panel_status(panel, {panel.id: DeployedPanel(panel.id, "Old", GOOD_SOURCE)}) == "modified"
    )
    assert (
        panel_status(panel, {panel.id: DeployedPanel(panel.id, "Gathering", OTHER_SOURCE)})
        == "modified"
    )
    disabled = Panel(panel.id, panel.title, panel.source, False, stamp, stamp)
    assert panel_status(disabled, {panel.id: same}) == "modified"
    assert panel_status(disabled, {}) == "draft"
