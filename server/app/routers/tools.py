"""Executing provider tools, behind the confirmation chokepoint.

The client calls this after the user taps a suggested action's "send" button.
Irreversible slugs come back refused with ``requires_confirmation`` set; the app
shows a sheet naming exactly what will happen, then retries with ``confirm``.
"""

from __future__ import annotations

from fastapi import APIRouter, Depends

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
