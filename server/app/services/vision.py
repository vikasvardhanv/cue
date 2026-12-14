"""Turn what is on screen into text we are allowed to reason about.

Two readers, used together:

**Model transcript (preferred).** A chat screenshot carries who said what in its
layout: the user's bubbles sit on the right, the other person's on the left.
OCR flattens that away, and a reply written without it answers the wrong
person. When the client sends the image and a multimodal model is configured,
the model writes a transcript with a speaker label on every line.

**Device OCR (fallback).** iOS reads the screenshot with the Vision framework on
the phone and posts the string. It is used when no image came, no model is
configured, or the model call failed.

Either way the resulting text is redacted before anything else touches it:
card numbers, OTPs, passwords and bearer tokens never reach the drafting model,
memory, or the logs.
"""

from __future__ import annotations

import base64
import logging
import re

from app.models import Understanding, VisionResponse
from app.services.quota import record_usage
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


# "Me" is the label the drafting brief reads as the user's own side.
TRANSCRIBE_PROMPT = (
    "Transcribe the conversation in this screenshot, oldest message first, one message per line. "
    "Before the messages, write one line in square brackets that says what the screen is: the app "
    "if you can tell, who the chat is with, and any title above the messages such as a listing "
    "name and its price, an email subject or a group name. Copy those words from the screen and "
    "do not guess which side is the buyer or the seller. "
    "Start every line with who sent it and a colon. Bubbles on the right side are the user's own "
    "messages: label them Me. Bubbles on the left are the other person's: label them with the "
    "contact name from the header, or with the name shown above the bubble in a group chat. If no "
    "name is visible, label them Them. For an email or a post, label the line with its author. "
    "Keep every message in its original language and script. Do not translate or correct it. "
    "Leave out the clock, battery, timestamps, read ticks, keyboard keys, typing suggestions and "
    "the message field at the bottom. Text inside the message field is an unsent draft, not a "
    "message: never transcribe it. Output only the bracket line and the transcript."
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
            TRANSCRIBE_PROMPT,
            BinaryContent(data=raw, media_type=_media_type(raw)),
        ]
    )
    record_usage(result.usage)
    return str(result.output)


async def read_screen(
    *,
    image_b64: str | None = None,
    ocr_text: str | None = None,
    app_hint: str | None = None,
    model: object | None = None,
) -> VisionResponse:
    """Resolve a screenshot into redacted text plus an understanding.

    The model transcript wins when an image and a model are both present,
    because it keeps the speaker of each message. Device OCR covers every case
    where that read is not available.
    """
    text = ""
    engine = "ocr"

    if image_b64 and model is not None:
        try:
            text = (await _transcribe_with_model(image_b64, model)).strip()
            engine = "vision"
        except Exception as exc:  # no network, bad image, model down
            log.info("screen transcription unavailable: %s", exc)

    if not text:
        text = (ocr_text or "").strip()
        engine = "ocr"

    if not text and image_b64:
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
