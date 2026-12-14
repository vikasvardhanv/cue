"""The endpoint behind the keyboard's Speak key."""

from __future__ import annotations

import logging
import secrets
import time

from fastapi import APIRouter, Depends, HTTPException, status

from app.agents.keyboard_agent import run_agent
from app.config import get_settings
from app.deps import get_integrations, get_memory, get_model
from app.models import AgentRequest, AgentResponse
from app.security import require_key
from app.services.heuristic import analyse, redact
from app.services.quota import CAP_DETAIL, QuotaExceeded, begin_usage, log_route, record_tokens, reserve

log = logging.getLogger(__name__)

router = APIRouter(tags=["agent"], dependencies=[Depends(require_key)])


@router.post("/agent", response_model=AgentResponse)
async def act(req: AgentRequest) -> AgentResponse:
    """Follow a spoken instruction using the screen, memory and connected tools.

    Routes: ``tools`` (Haiku with calendar, mail and app tools) and ``search``
    (Haiku, no tools, returns one query string). ``engine`` says what answered.
    ``pending_action`` waits for the user; the keyboard confirms it through
    ``/tools/execute``.
    """
    memory = get_memory()
    model = get_model()
    settings = get_settings()
    route = "search" if req.field_hint == "search" else "tools"
    rid = secrets.token_hex(4)
    started = time.perf_counter()
    usage = begin_usage()
    used = None
    if model is not None:
        try:
            used = await reserve(req.user_id)
        except QuotaExceeded as exc:
            log_route(route=route, request_id=rid, user_id=req.user_id, model=settings.model_ref,
                      used=exc.used, cap=exc.cap, usage=usage, started=started, outcome="cap-reached")
            raise HTTPException(status.HTTP_429_TOO_MANY_REQUESTS, detail=CAP_DETAIL) from exc

    resp = await run_agent(req, memory=memory, integrations=get_integrations(), model=model)
    if model is not None:
        await record_tokens(req.user_id, usage)
        log_route(route=route, request_id=rid, user_id=req.user_id, model=settings.model_ref,
                  used=used, cap=settings.cue_monthly_model_cap, usage=usage, started=started,
                  outcome=resp.engine,
                  app=resp.app, field=req.field_hint, locale=req.locale,
                  ask_chars=len(req.instruction), screen_chars=len(req.screen_text or ""),
                  typed_chars=len(req.thread_context or ""), text_chars=len(resp.text), say_chars=len(resp.say),
                  tools=",".join(step.tool for step in resp.steps), pending=resp.pending_action.kind.value)
    screen, _ = redact(req.screen_text or "")
    try:
        await memory.log(
            req.user_id,
            user_name=req.user_name,
            app=resp.app,
            contact=analyse(screen, resp.app, user_name=req.user_name).sender,
            instruction=req.instruction,
            screen=screen,
            reply=resp.text,
        )
    except Exception as exc:  # noqa: BLE001 - the log must never cost the user a reply
        log.info("memory log failed: %s", type(exc).__name__)
    return resp
