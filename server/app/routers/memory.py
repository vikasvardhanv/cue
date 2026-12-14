"""Memory inspection and manual capture.

The keyboard does not need this endpoint to draft — memory is consulted inside
``/draft``. It exists so the app can show the user what Cue believes about them
and let them delete it. A personal assistant that remembers things owes the user
a view of the memory and a way to correct it.
"""

from __future__ import annotations

from fastapi import APIRouter, Depends, Query

from app.deps import get_memory
from app.models import MemoryAddRequest, MemoryResponse
from app.security import require_key
from app.services.memory import should_remember

router = APIRouter(tags=["memory"], dependencies=[Depends(require_key)])


@router.get("/memory", response_model=MemoryResponse)
async def list_facts(user_id: str = Query(default="demo"), limit: int = Query(default=50, ge=1, le=200)):
    facts = await get_memory().all(user_id, limit=limit)
    return MemoryResponse(facts=facts)


@router.post("/memory", response_model=MemoryResponse)
async def add_fact(req: MemoryAddRequest) -> MemoryResponse:
    """Store a fact the user explicitly asked Cue to remember.

    Explicit saves skip the ``should_remember`` heuristic: the user said to keep
    it, so it is kept. The heuristic only guards automatic capture.
    """
    if req.text.strip():
        await get_memory().add(req.user_id, req.text.strip(), req.metadata)
    facts = await get_memory().all(req.user_id)
    return MemoryResponse(facts=facts)


@router.post("/memory/forget", response_model=MemoryResponse)
async def forget_fact(req: MemoryAddRequest) -> MemoryResponse:
    """Delete one saved fact, matched by its exact text."""
    await get_memory().forget(req.user_id, req.text)
    return MemoryResponse(facts=await get_memory().all(req.user_id))


@router.get("/memory/candidate")
async def is_worth_remembering(text: str = Query(min_length=1)) -> dict:
    """Debug helper: would automatic capture keep this sentence?"""
    return {"keep": should_remember(text)}
