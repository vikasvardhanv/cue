"""Screenshot understanding.

The share extension and the Back Tap shortcut post a screenshot plus the
device's own OCR text. An older build posts the OCR text alone.

Route ``vision`` is one Haiku image call whenever an image came: the model
writes a transcript that says who sent each message. The OCR text is the
fallback. Every response reports which engine read the image and what was
redacted before it was stored or forwarded.
"""

from __future__ import annotations

import logging
import secrets
import time

from fastapi import APIRouter, Depends, HTTPException, status

from app.config import get_settings
from app.deps import get_vision_model
from app.models import VisionRequest, VisionResponse
from app.security import require_key
from app.services.quota import CAP_DETAIL, QuotaExceeded, begin_usage, log_route, record_tokens, reserve
from app.routers.draft import create_drafts
from app.services.vision import read_screen

log = logging.getLogger(__name__)

router = APIRouter(tags=["vision"], dependencies=[Depends(require_key)])


@router.post("/vision", response_model=VisionResponse)
async def read(req: VisionRequest) -> VisionResponse:
    settings = get_settings()
    model = get_vision_model()
    calls_model = model is not None and bool(req.image_b64)
    rid = secrets.token_hex(4)
    started = time.perf_counter()
    usage = begin_usage()
    user_id = req.user_id or "anonymous"
    used = None
    if calls_model:
        try:
            used = await reserve(user_id)
        except QuotaExceeded as exc:
            log_route(route="vision", request_id=rid, user_id=user_id, model=settings.vision_model_name,
                      used=exc.used, cap=exc.cap, usage=usage, started=started, outcome="cap-reached")
            raise HTTPException(status.HTTP_429_TOO_MANY_REQUESTS, detail=CAP_DETAIL) from exc

    resp = await read_screen(
        image_b64=req.image_b64,
        ocr_text=req.ocr_text,
        app_hint=req.app_hint,
        model=model,
    )
    if calls_model:
        await record_tokens(user_id, usage)
        log_route(route="vision", request_id=rid, user_id=user_id, model=settings.vision_model_name,
                  used=used, cap=settings.cue_monthly_model_cap, usage=usage, started=started,
                  outcome=resp.engine,
                  app=resp.understanding.app, image_kb=len(req.image_b64 or "") * 3 // 4096,
                  ocr_chars=len(req.ocr_text or ""), out_chars=len(resp.screen_text),
                  out_lines=len(resp.screen_text.splitlines()), redactions=len(resp.redactions))
    if req.draft is not None and resp.screen_text:
        # Same request, so the reply is ready when the keyboard opens. A failure
        # here keeps the read; the keyboard then asks /draft itself.
        draft_req = req.draft.model_copy(
            update={"screen_text": resp.screen_text, "user_id": user_id, "image_b64": None}
        )
        try:
            resp.drafted = await create_drafts(draft_req)
        except Exception as exc:  # noqa: BLE001
            log.info("draft with the read failed: %s", type(exc).__name__)
    return resp
