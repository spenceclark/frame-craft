"""The panel and deployment endpoints, on an app that includes only this router."""

from __future__ import annotations

import os
from collections.abc import Iterator
from pathlib import Path
from typing import Protocol, cast

import pytest
from deploy_testkit import (
    BAD_MARKER,
    GOOD_SOURCE,
    ORIGINAL_GENERATED,
    OTHER_SOURCE,
    FakeValidator,
    folder_listing,
    load_generated,
    make_addon,
    make_service,
)
from fastapi import FastAPI
from fastapi.routing import APIRoute
from fastapi.testclient import TestClient

from framecraft import config, deployment_api
from framecraft.deployment import DeploymentService
from framecraft.panels import MAX_PROMPT_CHARS

LIB = config.LIBRARY_VERSION
PANEL_KEYS = {
    "id",
    "title",
    "source",
    "enabled",
    "created_at",
    "updated_at",
    "status",
    "prompt",
}
STATUS_KEYS = {
    "target",
    "deployed_revision",
    "deployed_at",
    "pending_changes",
    "can_rollback",
    "library_version",
}


def _client(svc: DeploymentService) -> TestClient:
    app = FastAPI()
    app.include_router(deployment_api.router)
    app.dependency_overrides[deployment_api.get_service] = lambda: svc
    return TestClient(app)


@pytest.fixture
def client(service: DeploymentService) -> Iterator[TestClient]:
    """Client on a service whose target is the temporary addon folder."""
    with _client(service) as test_client:
        yield test_client


@pytest.fixture
def bare_client(data_dir: Path, validator: FakeValidator) -> Iterator[TestClient]:
    """Client on a service with no target configured."""
    with _client(make_service(data_dir, validator=validator)) as test_client:
        yield test_client


class _Reply(Protocol):
    @property
    def status_code(self) -> int: ...
    @property
    def text(self) -> str: ...
    def json(self) -> object: ...


def _error(response: _Reply, status: int, code: str) -> dict[str, object]:
    assert response.status_code == status, response.text
    body = cast(dict[str, dict[str, object]], response.json())
    assert set(body) == {"error"}
    assert set(body["error"]) == {"code", "message", "details"}
    assert body["error"]["code"] == code
    assert isinstance(body["error"]["message"], str) and body["error"]["message"]
    return body["error"]


def _create(client: TestClient, title: str = "Gathering", source: str = GOOD_SOURCE) -> str:
    response = client.post("/api/panels", json={"title": title, "source": source, "enabled": True})
    assert response.status_code == 201, response.text
    return cast(str, response.json()["id"])


# -- panels ------------------------------------------------------------------------------------


def test_panel_crud(client: TestClient) -> None:
    assert client.get("/api/panels").json() == {"panels": []}

    created = client.post(
        "/api/panels", json={"title": "Gathering", "source": GOOD_SOURCE, "enabled": True}
    )
    assert created.status_code == 201
    panel = created.json()
    assert set(panel) == PANEL_KEYS
    assert (panel["title"], panel["source"], panel["enabled"]) == ("Gathering", GOOD_SOURCE, True)
    assert panel["status"] == "draft"
    assert panel["created_at"].endswith("Z")

    assert client.get("/api/panels").json() == {"panels": [panel]}
    assert client.get(f"/api/panels/{panel['id']}").json() == panel

    renamed = client.put(f"/api/panels/{panel['id']}", json={"title": "Mining"})
    assert renamed.status_code == 200
    assert renamed.json()["title"] == "Mining"
    assert renamed.json()["source"] == GOOD_SOURCE
    toggled = client.put(f"/api/panels/{panel['id']}", json={"enabled": False})
    assert toggled.json()["enabled"] is False and toggled.json()["title"] == "Mining"
    edited = client.put(f"/api/panels/{panel['id']}", json={"source": OTHER_SOURCE})
    assert edited.json()["source"] == OTHER_SOURCE
    # A full Panel object is fine too; unknown keys are ignored.
    full = client.put(f"/api/panels/{panel['id']}", json={**edited.json(), "enabled": True})
    assert full.status_code == 200 and full.json()["enabled"] is True

    copy = client.post(f"/api/panels/{panel['id']}/duplicate")
    assert copy.status_code == 201
    assert copy.json()["id"] != panel["id"] and copy.json()["enabled"] is False

    deleted = client.delete(f"/api/panels/{panel['id']}")
    assert deleted.status_code == 204 and deleted.content == b""
    assert [p["id"] for p in client.get("/api/panels").json()["panels"]] == [copy.json()["id"]]


def test_description_is_saved_restored_and_kept_out_of_deploy_status(
    client: TestClient,
) -> None:
    created = client.post(
        "/api/panels",
        json={"title": "Herbs", "source": GOOD_SOURCE, "prompt": "  Track my herbs  "},
    )
    assert created.status_code == 201, created.text
    panel = created.json()
    assert panel["prompt"] == "Track my herbs"
    assert client.get(f"/api/panels/{panel['id']}").json()["prompt"] == "Track my herbs"

    # Updates without a prompt (rename, enable) keep it; an explicit prompt replaces it.
    renamed = client.put(f"/api/panels/{panel['id']}", json={"title": "Herbalism"})
    assert renamed.json()["prompt"] == "Track my herbs"
    edited = client.put(
        f"/api/panels/{panel['id']}",
        json={"source": OTHER_SOURCE, "prompt": "Add a bar for each herb"},
    )
    assert edited.json()["prompt"] == "Add a bar for each herb"

    copy = client.post(f"/api/panels/{panel['id']}/duplicate").json()
    assert copy["prompt"] == "Add a bar for each herb"

    too_long = "x" * (MAX_PROMPT_CHARS + 1)
    _error(
        client.put(f"/api/panels/{panel['id']}", json={"prompt": too_long}),
        422,
        "invalid_panel",
    )
    _error(
        client.post(
            "/api/panels", json={"title": "Long", "source": GOOD_SOURCE, "prompt": too_long}
        ),
        422,
        "invalid_panel",
    )
    _error(
        client.post("/api/panels", json={"title": "T", "source": GOOD_SOURCE, "prompt": 5}),
        422,
        "invalid_request",
    )


def test_prompt_defaults_to_empty(client: TestClient) -> None:
    panel_id = _create(client)
    assert client.get(f"/api/panels/{panel_id}").json()["prompt"] == ""


def test_enabled_defaults_to_true(client: TestClient) -> None:
    response = client.post("/api/panels", json={"title": "Gathering", "source": GOOD_SOURCE})
    assert response.status_code == 201 and response.json()["enabled"] is True


def test_unknown_panel_is_404(client: TestClient) -> None:
    missing = "00000000-0000-4000-8000-000000000000"
    _error(client.get(f"/api/panels/{missing}"), 404, "panel_not_found")
    _error(client.put(f"/api/panels/{missing}", json={"title": "x"}), 404, "panel_not_found")
    _error(client.delete(f"/api/panels/{missing}"), 404, "panel_not_found")
    _error(client.post(f"/api/panels/{missing}/duplicate"), 404, "panel_not_found")
    _error(client.delete("/api/panels/not-a-uuid"), 404, "panel_not_found")


def test_invalid_source_is_422_with_diagnostics(client: TestClient) -> None:
    response = client.post(
        "/api/panels", json={"title": "Broken", "source": f"root = Nope({BAD_MARKER})"}
    )
    error = _error(response, 422, "invalid_source")
    details = cast(dict[str, list[dict[str, object]]], error["details"])
    assert details["errors"][0]["code"] == "unknown-component"
    assert details["unresolved"] == ["missing"]
    assert client.get("/api/panels").json() == {"panels": []}

    panel_id = _create(client)
    _error(
        client.put(f"/api/panels/{panel_id}", json={"source": BAD_MARKER}), 422, "invalid_source"
    )
    assert client.get(f"/api/panels/{panel_id}").json()["source"] == GOOD_SOURCE


def test_out_of_bounds_fields_are_422(client: TestClient) -> None:
    too_long = "x" * (config.MAX_TITLE_CHARS + 1)
    _error(
        client.post("/api/panels", json={"title": too_long, "source": GOOD_SOURCE}),
        422,
        "invalid_panel",
    )
    _error(
        client.post("/api/panels", json={"title": "nul\x00", "source": GOOD_SOURCE}),
        422,
        "invalid_panel",
    )
    huge = "a" * (config.MAX_SOURCE_BYTES + 1)
    _error(client.post("/api/panels", json={"title": "Huge", "source": huge}), 422, "invalid_panel")
    assert client.get("/api/panels").json() == {"panels": []}


@pytest.mark.parametrize(
    "body",
    [
        {},
        {"title": "No source"},
        {"title": 5, "source": GOOD_SOURCE},
        {"title": "T", "source": GOOD_SOURCE, "enabled": "yes"},
        {"title": "T", "source": ["a list"]},
        ["not", "an", "object"],
    ],
)
def test_malformed_bodies_use_the_error_envelope(client: TestClient, body: object) -> None:
    error = _error(client.post("/api/panels", json=body), 422, "invalid_request")
    details = error["details"]
    assert isinstance(details, list) and details
    assert GOOD_SOURCE not in repr(error)
    assert client.get("/api/panels").json() == {"panels": []}


def test_invalid_json_uses_the_error_envelope(client: TestClient) -> None:
    response = client.post(
        "/api/panels", content=b"{ nope", headers={"content-type": "application/json"}
    )
    _error(response, 422, "invalid_request")
    _error(client.post("/api/deployment", json={}), 422, "invalid_request")
    _error(client.post("/api/deployment/target", json={"path": ""}), 422, "invalid_request")
    _error(client.post("/api/deployment/target", json={"path": 7}), 422, "invalid_request")


def test_unpaired_surrogate_in_a_body_is_a_clean_422(client: TestClient) -> None:
    headers = {"content-type": "application/json"}
    for raw in (
        b'{"title": "T", "source": "root = Text(\\"\\ud800\\")"}',
        b'{"title": "bad \\udfff", "source": "root = 1"}',
    ):
        response = client.post("/api/panels", content=raw, headers=headers)
        assert response.status_code == 422, response.text
        assert set(response.json()) == {"error"}
        assert response.json()["error"]["code"] in {"invalid_request", "invalid_panel"}
    panel_id = _create(client)
    response = client.put(
        f"/api/panels/{panel_id}", content=b'{"source": "\\ud800"}', headers=headers
    )
    assert response.status_code == 422, response.text
    assert client.get(f"/api/panels/{panel_id}").json()["source"] == GOOD_SOURCE


def test_oversized_request_is_413(client: TestClient) -> None:
    body = {"title": "Big", "source": "a" * (deployment_api.MAX_REQUEST_BYTES + 1)}
    _error(client.post("/api/panels", json=body), 413, "request_too_large")
    assert client.get("/api/panels").json() == {"panels": []}


def test_panel_limit_is_409(client: TestClient) -> None:
    for index in range(config.MAX_PANELS):
        _create(client, title=f"Panel {index}")
    response = client.post("/api/panels", json={"title": "One more", "source": GOOD_SOURCE})
    _error(response, 409, "panel_limit")
    assert len(client.get("/api/panels").json()["panels"]) == config.MAX_PANELS


def test_validator_unavailable_is_503(
    client: TestClient, validator: FakeValidator, addon: Path
) -> None:
    panel_id = _create(client)
    validator.unavailable = TimeoutError("validation timed out after 10s")
    _error(
        client.post("/api/panels", json={"title": "New", "source": OTHER_SOURCE}),
        503,
        "validator_unavailable",
    )
    _error(
        client.put(f"/api/panels/{panel_id}", json={"source": OTHER_SOURCE}),
        503,
        "validator_unavailable",
    )
    _error(
        client.post("/api/deployment", json={"expected_library_version": LIB}),
        503,
        "validator_unavailable",
    )
    assert folder_listing(addon)[config.GENERATED_FILE_NAME] == ORIGINAL_GENERATED
    # Toggling does not need the validator.
    assert client.put(f"/api/panels/{panel_id}", json={"enabled": False}).status_code == 200


# -- deployment --------------------------------------------------------------------------------


def test_status_before_anything_is_configured(bare_client: TestClient) -> None:
    status = bare_client.get("/api/deployment").json()
    assert status == {
        "target": None,
        "deployed_revision": None,
        "deployed_at": None,
        "pending_changes": False,
        "can_rollback": False,
        "library_version": LIB,
    }
    _create(bare_client)
    _error(
        bare_client.post("/api/deployment", json={"expected_library_version": LIB}),
        409,
        "target_not_configured",
    )


def test_configuring_the_target(bare_client: TestClient, addon: Path, tmp_path: Path) -> None:
    wrong = make_addon(tmp_path / "wrong", name="SomethingElse")
    error = _error(
        bare_client.post("/api/deployment/target", json={"path": str(wrong)}), 422, "target_invalid"
    )
    assert cast(dict[str, str], error["details"])["path"] == str(wrong)
    assert bare_client.get("/api/deployment").json()["target"] is None
    for bad in ("relative/FrameCraft", str(addon / ".." / "FrameCraft"), str(tmp_path / "nope")):
        _error(
            bare_client.post("/api/deployment/target", json={"path": bad}), 422, "target_invalid"
        )

    response = bare_client.post("/api/deployment/target", json={"path": str(addon)})
    assert response.status_code == 200
    status = response.json()
    assert set(status) == STATUS_KEYS
    assert set(status["target"]) == {"path", "valid", "message"}
    assert (status["target"]["path"], status["target"]["valid"]) == (str(addon), True)
    assert bare_client.get("/api/deployment").json() == status
    assert folder_listing(addon)[config.GENERATED_FILE_NAME] == ORIGINAL_GENERATED


def test_deploy_and_rollback_over_http(client: TestClient, addon: Path) -> None:
    generated = addon / config.GENERATED_FILE_NAME
    panel_id = _create(client)
    hidden = client.post(
        "/api/panels", json={"title": "Hidden", "source": OTHER_SOURCE, "enabled": False}
    ).json()["id"]
    assert client.get("/api/deployment").json()["pending_changes"] is True
    _error(client.post("/api/deployment/rollback"), 409, "nothing_to_rollback")

    response = client.post("/api/deployment", json={"expected_library_version": LIB})
    assert response.status_code == 200
    result = response.json()
    assert set(result) == {"revision", "target_path", "panel_count", "message"}
    assert result["message"] == "Written. Type /reload in WoW."
    assert result["panel_count"] == 1
    assert result["target_path"] == str(generated)
    loaded = load_generated(generated.read_text("ascii"))
    assert loaded["revision"] == result["revision"]
    assert loaded["panels"] == [{"id": panel_id, "title": "Gathering", "source": GOOD_SOURCE}]

    status = client.get("/api/deployment").json()
    assert status["deployed_revision"] == result["revision"]
    assert status["pending_changes"] is False and status["can_rollback"] is False
    by_id = {p["id"]: p["status"] for p in client.get("/api/panels").json()["panels"]}
    assert by_id == {panel_id: "deployed", hidden: "draft"}

    client.put(f"/api/panels/{panel_id}", json={"title": "Second"})
    assert client.get(f"/api/panels/{panel_id}").json()["status"] == "modified"
    second = client.post(
        "/api/deployment",
        json={"expected_library_version": LIB, "expected_revision": result["revision"]},
    ).json()
    assert client.get("/api/deployment").json()["can_rollback"] is True

    rolled = client.post("/api/deployment/rollback")
    assert rolled.status_code == 200
    restored = rolled.json()
    assert restored["message"] == "Written. Type /reload in WoW."
    assert restored["revision"] not in (result["revision"], second["revision"])
    loaded = load_generated(generated.read_text("ascii"))
    assert loaded["panels"] == [{"id": panel_id, "title": "Gathering", "source": GOOD_SOURCE}]
    _error(client.post("/api/deployment/rollback"), 409, "nothing_to_rollback")


def test_deploy_conflicts_are_409(client: TestClient, addon: Path) -> None:
    _create(client)
    _error(
        client.post("/api/deployment", json={"expected_library_version": "0.9.0"}),
        409,
        "library_version_mismatch",
    )
    _error(
        client.post(
            "/api/deployment",
            json={
                "expected_library_version": LIB,
                "expected_revision": "20200101T000000Z-deadbeef",
            },
        ),
        409,
        "revision_conflict",
    )
    assert folder_listing(addon)[config.GENERATED_FILE_NAME] == ORIGINAL_GENERATED
    first = client.post(
        "/api/deployment", json={"expected_library_version": LIB, "expected_revision": None}
    )
    assert first.status_code == 200
    _error(
        client.post(
            "/api/deployment", json={"expected_library_version": LIB, "expected_revision": None}
        ),
        409,
        "revision_conflict",
    )


def test_invalid_panel_at_deploy_is_422_with_per_panel_diagnostics(
    client: TestClient, service: DeploymentService, addon: Path
) -> None:
    _create(client)
    broken = service.panels.create("Broken", f"root = Nope({BAD_MARKER})")
    error = _error(
        client.post("/api/deployment", json={"expected_library_version": LIB}),
        422,
        "invalid_panels",
    )
    panels = cast(dict[str, list[dict[str, object]]], error["details"])["panels"]
    assert [p["id"] for p in panels] == [broken.id]
    assert panels[0]["title"] == "Broken"
    assert folder_listing(addon)[config.GENERATED_FILE_NAME] == ORIGINAL_GENERATED


def test_locked_file_is_503_and_the_file_survives(
    client: TestClient, addon: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    _create(client)
    before = folder_listing(addon)
    real = os.replace

    def locked(src: str | Path, dst: str | Path) -> None:
        if Path(dst).name == config.GENERATED_FILE_NAME:
            raise PermissionError(13, "Access is denied")
        real(src, dst)

    monkeypatch.setattr(os, "replace", locked)
    error = _error(
        client.post("/api/deployment", json={"expected_library_version": LIB}), 503, "write_failed"
    )
    assert "locked" in cast(str, error["message"])
    assert folder_listing(addon) == before


def test_a_request_cannot_choose_the_output_path(
    client: TestClient, addon: Path, tmp_path: Path
) -> None:
    elsewhere = make_addon(tmp_path / "elsewhere")
    decoy = str(elsewhere / config.GENERATED_FILE_NAME)
    created = client.post(
        "/api/panels",
        json={"title": "Gathering", "source": GOOD_SOURCE, "path": decoy, "target_path": decoy},
    )
    assert created.status_code == 201
    response = client.post(
        "/api/deployment",
        json={
            "expected_library_version": LIB,
            "path": decoy,
            "target": {"path": str(elsewhere)},
            "target_path": decoy,
        },
    )
    assert response.status_code == 200
    assert response.json()["target_path"] == str(addon / config.GENERATED_FILE_NAME)
    assert folder_listing(elsewhere)[config.GENERATED_FILE_NAME] == ORIGINAL_GENERATED
    assert folder_listing(addon)[config.GENERATED_FILE_NAME] != ORIGINAL_GENERATED


# -- wiring ------------------------------------------------------------------------------------


def test_create_router_with_a_fixed_service(service: DeploymentService) -> None:
    app = FastAPI()
    app.include_router(deployment_api.create_router(service))
    with TestClient(app) as test_client:
        assert test_client.get("/api/panels").json() == {"panels": []}
        panel_id = _create(test_client)
    assert [p["id"] for p in service.list_panels()] == [panel_id]


def test_default_service_comes_from_local_configuration_only(tmp_path: Path) -> None:
    svc = deployment_api.get_service()
    assert svc.data_dir == (tmp_path / "env-data").resolve()
    assert svc.configured_target() is None
    assert svc.candidate_target() == tmp_path / "env-addon" / config.ADDON_NAME
    # Building the service and asking for its status creates nothing on disk.
    status = svc.status()
    assert status.target is not None and status.target.valid is False
    assert not (tmp_path / "env-data").exists()


def test_router_exposes_exactly_the_contract_paths() -> None:
    routes = {
        (method, route.path)
        for route in deployment_api.router.routes
        if isinstance(route, APIRoute)
        for method in route.methods or set[str]()
    }
    assert routes == {
        ("GET", "/api/panels"),
        ("POST", "/api/panels"),
        ("GET", "/api/panels/{panel_id}"),
        ("PUT", "/api/panels/{panel_id}"),
        ("DELETE", "/api/panels/{panel_id}"),
        ("POST", "/api/panels/{panel_id}/duplicate"),
        ("GET", "/api/deployment"),
        ("POST", "/api/deployment/target"),
        ("POST", "/api/deployment"),
        ("POST", "/api/deployment/rollback"),
    }
