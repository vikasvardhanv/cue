"""Dictation cleanup.

Recognition happens on the phone (``SFSpeechRecognizer``), inside the keyboard.
This endpoint only tidies the transcript, so it is small, fast and identical on
every deployment. It never calls a model: the words the user spoke must come
back unchanged apart from hesitations and punctuation.
"""

from __future__ import annotations

from fastapi import APIRouter, Depends

from app.models import VoiceRequest, VoiceResponse
from app.security import require_key
from app.services.voice import alternates, clean_transcript, shape

router = APIRouter(tags=["voice"], dependencies=[Depends(require_key)])


@router.post("/voice", response_model=VoiceResponse)
async def polish(req: VoiceRequest) -> VoiceResponse:
    cleaned = clean_transcript(req.transcript)
    shaped = shape(cleaned, req.style) or cleaned
    return VoiceResponse(text=shaped, alternates=alternates(shaped, req.style))
