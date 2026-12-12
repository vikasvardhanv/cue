"""The endpoint behind the keyboard's Speak key."""

from __future__ import annotations

import logging

from fastapi import APIRouter, Depends

from app.agents.keyboard_agent import run_agent
from app.deps import get_integrations, get_memory, get_model
from app.models import AgentRequest, AgentResponse
from app.security import require_key
from app.services.heuristic import analyse, redact

log = logging.getLogger(__name__)

router = APIRouter(tags=["agent"], dependencies=[Depends(require_key)])


@router.post("/agent", response_model=AgentResponse)
async def act(req: AgentRequest) -> AgentResponse:
    """Follow a spoken instruction using the screen, memory and connected tools.

    ``engine`` says what answered. ``pending_action`` is an action that waits
    for the user: the keyboard confirms it through ``/tools/execute``.
    """
    memory = get_memory()
    resp = await run_agent(req, memory=memory, integrations=get_integrations(), model=get_model())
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
