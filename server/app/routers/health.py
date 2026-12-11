"""Health and capability discovery.

The keyboard calls this on launch to learn what the server can actually do on
this deployment, so the UI can hide a voice chip on a server that has no model,
or show a "connect Gmail" prompt on one running on fixtures. Reporting
capabilities beats letting the client assume them.
"""

from __future__ import annotations

from fastapi import APIRouter, Depends

from app import __version__
from app.config import get_settings
from app.deps import (
    engine_name,
    get_integrations,
    get_memory,
    llm_model_ref,
    vision_enabled,
)
from app.models import HealthResponse
from app.security import require_key

router = APIRouter(tags=["health"])


@router.get("/health", response_model=HealthResponse, dependencies=[Depends(require_key)])
async def health() -> HealthResponse:
    settings = get_settings()
    return HealthResponse(
        ok=True,
        engine=engine_name(),
        model=llm_model_ref() or "",
        integrations=get_integrations().name,
        memory=get_memory().name,
        version=__version__,
    )


@router.get("/capabilities")
async def capabilities() -> dict:
    """What this build can do, derived from configuration rather than guesses.

    Deliberately unauthenticated. This is the endpoint a client calls to find out
    whether it needs a key at all; locking it behind that key would make the
    question unanswerable. It reports features, never data.
    """
    settings = get_settings()
    llm = engine_name() == "llm"
    return {
        "protocol_version": 1,
        "engine": engine_name(),
        "model": llm_model_ref() or "",
        "llm": llm,
        "vision": vision_enabled(),  # server-side OCR needs a multimodal model; device OCR always works
        "voice": True,  # shaping is local; recognition is on-device
        "integrations": get_integrations().name,
        "integration_connect": bool(settings.composio_api_key),
        "memory": get_memory().name,
        "auth_required": bool(settings.cue_api_key),
    }
