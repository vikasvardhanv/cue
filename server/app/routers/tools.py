"""Executing provider tools, behind the confirmation chokepoint.

The client calls this after the user taps a suggested action's "send" button.
Irreversible slugs come back refused with ``requires_confirmation`` set; the app
shows a sheet naming exactly what will happen, then retries with ``confirm``.
"""

from __future__ import annotations

from fastapi import APIRouter, Depends
from pydantic import BaseModel

from app.deps import get_integrations
from app.models import ToolExecuteRequest, ToolExecuteResponse
from app.security import require_key
from app.services.actions import execute

router = APIRouter(tags=["tools"], dependencies=[Depends(require_key)])


@router.post("/tools/execute", response_model=ToolExecuteResponse)
async def run_tool(req: ToolExecuteRequest) -> ToolExecuteResponse:
    return await execute(
        get_integrations(),
        user_id=req.user_id,
        slug=req.slug,
        arguments=req.arguments,
        confirm=req.confirm,
    )


class ConnectRequest(BaseModel):
    user_id: str = "demo"
    toolkit: str


class ConnectResponse(BaseModel):
    url: str | None = None
    error: str = ""


class ConnectionsResponse(BaseModel):
    connected: list[str] = []
    error: str = ""


@router.get("/connections", response_model=ConnectionsResponse)
async def connections(user_id: str = "demo") -> ConnectionsResponse:
    """Which apps this user has finished connecting. The app polls this after sign-in."""
    integrations = get_integrations()
    if integrations.name != "composio":
        return ConnectionsResponse(error=getattr(integrations, "reason", ""))
    try:
        return ConnectionsResponse(connected=await integrations.connected_toolkits(user_id))
    except Exception as exc:  # noqa: BLE001 - report, never crash the app's check
        return ConnectionsResponse(error=f"Could not read connections ({type(exc).__name__}).")


@router.post("/connect", response_model=ConnectResponse)
async def connect(req: ConnectRequest) -> ConnectResponse:
    """A sign-in link for one app (gmail, googlecalendar, slack, ...).

    The user opens it in a browser and grants access there. No token passes
    through the phone.
    """
    integrations = get_integrations()
    if integrations.name != "composio":
        return ConnectResponse(error=getattr(integrations, "reason", "Apps cannot be connected on this server."))
    url = await integrations.connect_url(req.user_id, req.toolkit.strip().lower())
    return ConnectResponse(url=url, error="" if url else f"Could not start sign-in for that app. {getattr(integrations, 'last_error', '')}".strip())


@router.post("/disconnect", response_model=ConnectionsResponse)
async def disconnect(req: ConnectRequest) -> ConnectionsResponse:
    """Remove this user's sign-in for one app. Returns what is still connected."""
    integrations = get_integrations()
    if integrations.name != "composio":
        return ConnectionsResponse(error=getattr(integrations, "reason", ""))
    try:
        await integrations.disconnect(req.user_id, req.toolkit.strip().lower())
        return ConnectionsResponse(connected=await integrations.connected_toolkits(req.user_id))
    except Exception as exc:  # noqa: BLE001 - report, never crash the app
        return ConnectionsResponse(error=f"Could not disconnect ({type(exc).__name__}).")
