"""The endpoint the keyboard hits on every Back Tap."""

from __future__ import annotations

import logging
import secrets
import time

from fastapi import APIRouter, Depends, HTTPException, status

from app.config import get_settings
from app.deps import get_integrations, get_memory, get_model
from app.models import DraftRequest, DraftResponse
from app.security import require_key
from app.services.drafting import draft
from app.services.heuristic import redact
from app.services.quota import CAP_DETAIL, QuotaExceeded, begin_usage, log_route, record_tokens, reserve

log = logging.getLogger(__name__)

router = APIRouter(tags=["draft"], dependencies=[Depends(require_key)])


@router.post("/draft", response_model=DraftResponse)
async def create_drafts(req: DraftRequest) -> DraftResponse:
    """Turn whatever is on screen into replies the user can send with one tap.

    Route ``draft``: one Haiku call, no tools. With no model configured the
    template engine answers and no call is counted. A model that fails gives
    ``engine = "model-failed"`` and no replies.
    """
    memory = get_memory()
    model = get_model()
    settings = get_settings()
    rid = secrets.token_hex(4)
    started = time.perf_counter()
    usage = begin_usage()
    used = None
    if model is not None:
        try:
            used = await reserve(req.user_id)
        except QuotaExceeded as exc:
            log_route(route="draft", request_id=rid, user_id=req.user_id, model=settings.model_ref,
                      used=exc.used, cap=exc.cap, usage=usage, started=started, outcome="cap-reached")
            raise HTTPException(status.HTTP_429_TOO_MANY_REQUESTS, detail=CAP_DETAIL) from exc

    resp = await draft(req, memory=memory, integrations=get_integrations(), model=model)
    if model is not None:
        await record_tokens(req.user_id, usage)
        log_route(route="draft", request_id=rid, user_id=req.user_id, model=settings.model_ref,
                  used=used, cap=settings.cue_monthly_model_cap, usage=usage, started=started,
                  outcome=resp.engine,
                  app=resp.understanding.app, field=req.field_hint, locale=req.locale, style=req.style.value,
                  last_from=_side(resp.understanding.sender, req.user_name),
                  screen_chars=len(req.screen_text or ""), screen_lines=len((req.screen_text or "").splitlines()),
                  typed_chars=len(req.thread_context or ""), replies=len(resp.variants))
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


def _side(sender: str | None, me: str | None) -> str:
    """Whose message was last, without the name: the log holds no contact names."""
    if not sender:
        return "unknown"
    return "me" if sender.strip().lower() in {"me", (me or "me").strip().lower()} else "them"
