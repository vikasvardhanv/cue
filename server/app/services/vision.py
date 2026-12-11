"""Turn what is on screen into text we are allowed to reason about.

Two paths, both honest about their limits:

**Device OCR (the default).** iOS reads the Back Tap screenshot with the Vision
framework on the phone and posts the string. Pixels never leave the device, it
is free, and it works offline. This is the path the keyboard normally takes.

**Server vision (opt-in).** If a multimodal model is configured and no text was
supplied, we ask the model to transcribe the image. This is the only path where
a screenshot leaves the phone, so it stays off unless ``LLM_PROVIDER`` is set.

Either way the resulting text is redacted before anything else touches it:
card numbers, OTPs, passwords and bearer tokens never reach the model, memory,
or the logs.
"""

from __future__ import annotations

import base64
import logging
import re

from app.models import Understanding, VisionResponse
from app.services.heuristic import analyse, infer_understanding, redact

log = logging.getLogger(__name__)

# Status bar / navigation chrome that carries no conversational meaning.
_CHROME_RE = re.compile(
    r"^\s*(?:"
    r"\d{1,2}:\d{2}"  # clock
    r"|\d{1,3}\s*%"  # battery percent
    r"|(?:wi-?fi|lte|5g|4g|3g)\b"  # radios
    r"|(?:cancel|back|done|send|edit|<)\s*$"  # bare nav buttons
    r")\s*$",
    re.I,
)


def strip_ui_chrome(text: str) -> str:
    """Drop lines that are clearly interface furniture, keep everything else."""
    kept = [ln for ln in text.splitlines() if ln.strip() and not _CHROME_RE.match(ln)]
    return "\n".join(kept).strip()


def _media_type(raw: bytes) -> str:
    if raw.startswith(b"\x89PNG\r\n\x1a\n"):
        return "image/png"
    if raw.startswith(b"\xff\xd8\xff"):
        return "image/jpeg"
    return "image/png"


async def _transcribe_with_model(image_b64: str, model: object | None) -> str:
    """Ask a multimodal model to read the screenshot. Raises on any failure."""
    if model is None:
        raise RuntimeError("no multimodal model configured")
    from pydantic_ai import Agent, BinaryContent  # imported lazily: optional path

    raw = base64.b64decode(image_b64)
    agent = Agent(model, output_type=str, defer_model_check=True)
    result = await agent.run(
        [
            "Transcribe every piece of message text visible in this screenshot, "
            "in reading order. One message per line, prefixed with the sender name "
            "when one is shown. Output only the text. Do not describe the interface.",
            BinaryContent(data=raw, media_type=_media_type(raw)),
        ]
    )
    return str(result.output)


async def read_screen(
    *,
    image_b64: str | None = None,
    ocr_text: str | None = None,
    app_hint: str | None = None,
    model: object | None = None,
) -> VisionResponse:
    """Resolve a screenshot into redacted text plus an understanding.

    Device OCR wins when present because it is private and instant. The model
    path is a fallback for clients that cannot run Vision themselves.
    """
    text = (ocr_text or "").strip()
    engine = "ocr"

    if not text and image_b64:
        try:
            text = await _transcribe_with_model(image_b64, model)
            engine = "vision"
        except Exception as exc:  # no network, no key, model down
            log.info("screen transcription unavailable: %s", exc)
            return VisionResponse(
                understanding=Understanding(app=app_hint, confidence=0.0),
                screen_text="",
                engine="none",
            )

    text = strip_ui_chrome(text)
    cleaned, redactions = redact(text)
    sig = analyse(cleaned, app_hint)
    understanding = infer_understanding(sig, app_hint)
    # Vision output has no thread history, so we are honest about confidence.
    understanding.confidence = round(min(understanding.confidence, 0.55), 2)

    return VisionResponse(
        understanding=understanding,
        screen_text=cleaned,
        redactions=redactions,
        engine=engine,
    )
