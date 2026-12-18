"""HTTP endpoints for the panel library and deployment (docs/contracts.md section 7).

``router`` is included by ``framecraft.api:create_app``, which applies the Host, Origin and
CSRF checks to every router. This module adds no middleware and builds nothing at import:
the service is created per request by ``get_service`` (override it with
``app.dependency_overrides[get_service]``), or pass a service to ``create_router``.

Errors are ``{"error": {"code", "message", "details"}}``. The target folder can only be set
through ``POST /api/deployment/target``; no other request carries a path.

Annotations here are evaluated lazily (Python 3.14), so this module deliberately has no
``from __future__ import annotations``: the endpoint signatures refer to a local dependency.
"""

from collections.abc import Callable, Coroutine
from dataclasses import asdict
from typing import Annotated, Final, Literal

from fastapi import APIRouter, Depends, Request, Response
from fastapi.encoders import jsonable_encoder
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from fastapi.routing import APIRoute
from pydantic import BaseModel, ConfigDict, Field

from framecraft.deployment import (
    UNSET,
    DeployBusyError,
    DeploymentService,
    DeploymentStatus,
    DeploymentWriteError,
    DeployResult,
    InvalidPanelsError,
    InvalidSourceError,
    LibraryVersionMismatchError,
    NothingToRollBackError,
    RevisionConflictError,
    SerializationError,
    TargetInvalidError,
    TargetNotConfiguredError,
    ValidatorUnavailableError,
    create_default_service,
)
from framecraft.panels import (
    InvalidPanelError,
    PanelLimitError,
    PanelNotFoundError,
    StoreBusyError,
    StoreWriteError,
    StudioError,
)

__all__ = ["MAX_REQUEST_BYTES", "create_router", "error_response", "get_service", "router"]

MAX_REQUEST_BYTES: Final = 1024 * 1024
"""Largest accepted request body. A 64 KiB source fits with room for JSON escapes."""

_STATUS_BY_ERROR: Final[dict[type[StudioError], int]] = {
    PanelNotFoundError: 404,
    PanelLimitError: 409,
    InvalidPanelError: 422,
    InvalidSourceError: 422,
    InvalidPanelsError: 422,
    SerializationError: 422,
    ValidatorUnavailableError: 503,
    TargetNotConfiguredError: 409,
    TargetInvalidError: 409,
    LibraryVersionMismatchError: 409,
    RevisionConflictError: 409,
    DeployBusyError: 409,
    NothingToRollBackError: 409,
    DeploymentWriteError: 503,
    StoreBusyError: 503,
    StoreWriteError: 500,
}


# -- DTOs (Pydantic only at this boundary) -----------------------------------------------------


class _Request(BaseModel):
    model_config = ConfigDict(strict=True)


class PanelCreateRequest(_Request):
    title: str
    source: str
    enabled: bool = True
    prompt: str = ""


class PanelUpdateRequest(_Request):
    title: str | None = None
    source: str | None = None
    enabled: bool | None = None
    prompt: str | None = None


class TargetRequest(_Request):
    path: str = Field(min_length=1, max_length=1024)


class DeployRequest(_Request):
    expected_library_version: str
    expected_revision: str | None = None


class PanelResponse(BaseModel):
    id: str
    title: str
    source: str
    enabled: bool
    created_at: str
    updated_at: str
    status: Literal["draft", "deployed", "modified"]
    prompt: str = ""


class PanelListResponse(BaseModel):
    panels: list[PanelResponse]


class TargetResponse(BaseModel):
    path: str
    valid: bool
    message: str


class DeploymentStatusResponse(BaseModel):
    target: TargetResponse | None
    deployed_revision: str | None
    deployed_at: str | None
    pending_changes: bool
    can_rollback: bool
    library_version: str


class DeployResultResponse(BaseModel):
    revision: str
    target_path: str
    panel_count: int
    message: str


# -- error envelope --------------------------------------------------------------------------


def _envelope(status: int, code: str, message: str, details: object = None) -> JSONResponse:
    body = {"error": {"code": code, "message": message, "details": jsonable_encoder(details)}}
    return JSONResponse(status_code=status, content=body)


def error_response(error: StudioError, *, status: int | None = None) -> JSONResponse:
    """The contract's error body for a service error, with its HTTP status."""
    chosen = status if status is not None else _STATUS_BY_ERROR.get(type(error), 400)
    return _envelope(chosen, error.code, error.message, error.details)


def _validation_details(error: RequestValidationError) -> list[dict[str, object]]:
    """Field errors without echoing the submitted values back."""
    details: list[dict[str, object]] = []
    for item in error.errors()[:20]:
        location = [str(part) for part in item.get("loc", ())]
        details.append(
            {
                "loc": location,
                "type": str(item.get("type", "")),
                "message": str(item.get("msg", "")),
            }
        )
    return details


class EnvelopeRoute(APIRoute):
    """Route that turns service and request-validation errors into the contract's error body.

    An ``APIRouter`` cannot register exception handlers, so the conversion happens here and
    works no matter which application includes the router.
    """

    def get_route_handler(self) -> Callable[[Request], Coroutine[None, None, Response]]:
        original = super().get_route_handler()

        async def handler(request: Request) -> Response:
            declared = request.headers.get("content-length")
            if declared is not None and (
                not declared.isdigit() or int(declared) > MAX_REQUEST_BYTES
            ):
                return _envelope(
                    413,
                    "request_too_large",
                    f"The request is larger than {MAX_REQUEST_BYTES} bytes.",
                )
            try:
                return await original(request)
            except RequestValidationError as exc:
                return _envelope(
                    422,
                    "invalid_request",
                    "The request body does not have the expected fields.",
                    _validation_details(exc),
                )
            except StudioError as exc:
                return error_response(exc)

        return handler


# -- wiring ----------------------------------------------------------------------------------


def get_service() -> DeploymentService:
    """Default dependency: the service on Studio's data directory (see ``deployment``).

    Cheap to build (it only holds paths), so there is no module-level instance and nothing is
    read or written until an endpoint uses it.
    """
    return create_default_service()


def _status_response(status: DeploymentStatus) -> DeploymentStatusResponse:
    return DeploymentStatusResponse.model_validate(asdict(status))


def _result_response(result: DeployResult) -> DeployResultResponse:
    return DeployResultResponse.model_validate(asdict(result))


def create_router(service: DeploymentService | None = None) -> APIRouter:
    """Build the router. With ``service`` every endpoint uses it; otherwise ``get_service``."""

    def fixed_service() -> DeploymentService:
        assert service is not None
        return service

    provider = get_service if service is None else fixed_service
    dep = Depends(provider)
    api = APIRouter(route_class=EnvelopeRoute)

    @api.get("/api/panels")
    def list_panels(svc: Annotated[DeploymentService, dep]) -> PanelListResponse:
        return PanelListResponse.model_validate({"panels": svc.list_panels()})

    @api.post("/api/panels", status_code=201)
    def create_panel(
        body: PanelCreateRequest, svc: Annotated[DeploymentService, dep]
    ) -> PanelResponse:
        panel = svc.create_panel(body.title, body.source, enabled=body.enabled, prompt=body.prompt)
        return PanelResponse.model_validate(panel)

    @api.get("/api/panels/{panel_id}")
    def get_panel(panel_id: str, svc: Annotated[DeploymentService, dep]) -> PanelResponse:
        return PanelResponse.model_validate(svc.get_panel(panel_id))

    @api.put("/api/panels/{panel_id}")
    def update_panel(
        panel_id: str, body: PanelUpdateRequest, svc: Annotated[DeploymentService, dep]
    ) -> PanelResponse:
        panel = svc.update_panel(
            panel_id,
            title=body.title,
            source=body.source,
            enabled=body.enabled,
            prompt=body.prompt,
        )
        return PanelResponse.model_validate(panel)

    @api.post("/api/panels/{panel_id}/duplicate", status_code=201)
    def duplicate_panel(panel_id: str, svc: Annotated[DeploymentService, dep]) -> PanelResponse:
        return PanelResponse.model_validate(svc.duplicate_panel(panel_id))

    @api.delete("/api/panels/{panel_id}", status_code=204)
    def delete_panel(panel_id: str, svc: Annotated[DeploymentService, dep]) -> None:
        svc.delete_panel(panel_id)

    @api.get("/api/deployment")
    def deployment_status(svc: Annotated[DeploymentService, dep]) -> DeploymentStatusResponse:
        return _status_response(svc.status())

    @api.post("/api/deployment/target", response_model=DeploymentStatusResponse)
    def set_target(
        body: TargetRequest, svc: Annotated[DeploymentService, dep]
    ) -> DeploymentStatusResponse | JSONResponse:
        try:
            return _status_response(svc.set_target(body.path))
        except TargetInvalidError as exc:
            return error_response(exc, status=422)

    @api.post("/api/deployment")
    def deploy(body: DeployRequest, svc: Annotated[DeploymentService, dep]) -> DeployResultResponse:
        believed = body.expected_revision if "expected_revision" in body.model_fields_set else UNSET
        return _result_response(
            svc.deploy(body.expected_library_version, expected_revision=believed)
        )

    @api.post("/api/deployment/rollback")
    def rollback(svc: Annotated[DeploymentService, dep]) -> DeployResultResponse:
        return _result_response(svc.rollback())

    return api


router: Final = create_router()
