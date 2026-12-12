"""The endpoint the keyboard hits on every Back Tap."""

from __future__ import annotations

import logging

from fastapi import APIRouter, Depends

from app.deps import get_integrations, get_memory, get_model
from app.models import DraftRequest, DraftResponse
from app.security import require_key
from app.services.drafting import draft
from app.services.heuristic import redact

log = logging.getLogger(__name__)

router = APIRouter(tags=["draft"], dependencies=[Depends(require_key)])


@router.post("/draft", response_model=DraftResponse)
async def create_drafts(req: DraftRequest) -> DraftResponse:
    """Turn whatever is on screen into replies the user can send with one tap.

    Works with no API key: the heuristic engine answers, and ``engine`` in the
    response says so. When a model is configured but unreachable, the response
    still succeeds with ``engine = "heuristic-fallback"`` — a degraded reply beats
    an error in someone's message field.
    """
    memory = get_memory()
    resp = await draft(req, memory=memory, integrations=get_integrations(), model=get_model())
    try:
        await memory.log(
            req.user_id,
            user_name=req.user_name,
            app=resp.understanding.app,
            contact=resp.understanding.sender,
            screen=redact(req.screen_text or "")[0],
            reply=resp.variants[0].text if resp.variants else "",
        )
    except Exception as exc:  # noqa: BLE001 - the log must never cost the user a reply
        log.info("memory log failed: %s", type(exc).__name__)
    return resp
