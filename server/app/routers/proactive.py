"""Proactive cards: what the keyboard already knows."""

from __future__ import annotations

from fastapi import APIRouter, Depends

from app.deps import get_integrations
from app.models import ProactiveRequest, ProactiveResponse
from app.security import require_key
from app.services.proactive import build_suggestions

router = APIRouter(tags=["proactive"], dependencies=[Depends(require_key)])


@router.post("/proactive", response_model=ProactiveResponse)
async def suggestions(req: ProactiveRequest) -> ProactiveResponse:
    cards = await build_suggestions(
        get_integrations(),
        user_id=req.user_id,
        limit=req.limit,
        app_hint=req.app_hint,
    )
    return ProactiveResponse(suggestions=cards)
