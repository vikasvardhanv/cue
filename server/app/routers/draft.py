"""The endpoint the keyboard hits on every Back Tap."""

from __future__ import annotations

from fastapi import APIRouter, Depends

from app.deps import get_integrations, get_memory, get_model
from app.models import DraftRequest, DraftResponse
from app.security import require_key
from app.services.drafting import draft

router = APIRouter(tags=["draft"], dependencies=[Depends(require_key)])


@router.post("/draft", response_model=DraftResponse)
async def create_drafts(req: DraftRequest) -> DraftResponse:
    """Turn whatever is on screen into replies the user can send with one tap.

    Works with no API key: the heuristic engine answers, and ``engine`` in the
    response says so. When a model is configured but unreachable, the response
    still succeeds with ``engine = "heuristic-fallback"`` — a degraded reply beats
    an error in someone's message field.
    """
    return await draft(
        req,
        memory=get_memory(),
        integrations=get_integrations(),
        model=get_model(),
    )
