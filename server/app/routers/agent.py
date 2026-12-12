"""The endpoint behind the keyboard's Speak key."""

from __future__ import annotations

from fastapi import APIRouter, Depends

from app.agents.keyboard_agent import run_agent
from app.deps import get_integrations, get_memory, get_model
from app.models import AgentRequest, AgentResponse
from app.security import require_key

router = APIRouter(tags=["agent"], dependencies=[Depends(require_key)])


@router.post("/agent", response_model=AgentResponse)
async def act(req: AgentRequest) -> AgentResponse:
    """Follow a spoken instruction using the screen, memory and connected tools.

    ``engine`` says what answered. ``pending_action`` is an action that waits
    for the user: the keyboard confirms it through ``/tools/execute``.
    """
    return await run_agent(
        req,
        memory=get_memory(),
        integrations=get_integrations(),
        model=get_model(),
    )
