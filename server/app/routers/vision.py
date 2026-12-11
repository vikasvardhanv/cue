"""Screenshot understanding.

Two callers exist for this. The share extension posts a screenshot plus the
device's own OCR text after a Back Tap. The app may post an image alone on a
build where on-device Vision is unavailable.

Every response reports which engine read the image and what was redacted before
it was stored or forwarded.
"""

from __future__ import annotations

from fastapi import APIRouter, Depends

from app.deps import get_vision_model
from app.models import VisionRequest, VisionResponse
from app.security import require_key
from app.services.vision import read_screen

router = APIRouter(tags=["vision"], dependencies=[Depends(require_key)])


@router.post("/vision", response_model=VisionResponse)
async def read(req: VisionRequest) -> VisionResponse:
    return await read_screen(
        image_b64=req.image_b64,
        ocr_text=req.ocr_text,
        app_hint=req.app_hint,
        model=get_vision_model(),
    )
