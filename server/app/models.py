"""Wire contract for the Cue keyboard.

Every model here is mirrored one-for-one in `ios/Shared/Models.swift`.
If you change a field, change it in both places and bump `PROTOCOL_VERSION`.
"""

from __future__ import annotations

from datetime import datetime
from enum import StrEnum
from typing import Any, Literal

from pydantic import BaseModel, Field, model_validator

PROTOCOL_VERSION = 1


class Style(StrEnum):
    """The three response personalities the user can switch between."""

    FORMAL = "formal"
    CASUAL = "casual"
    FLIRTY = "flirty"
    AUTO = "auto"  # let the model pick the closest of the three


class Intent(StrEnum):
    """What the person on the other side is most likely asking for."""

    REPLY = "reply"
    SCHEDULE = "schedule"
    ANSWER_QUESTION = "answer_question"
    ACKNOWLEDGE = "acknowledge"
    DECLINE = "decline"
    FOLLOW_UP = "follow_up"
    UNKNOWN = "unknown"


class Variant(BaseModel):
    style: Style
    text: str = Field(max_length=1200)
    why: str = Field(
        default="",
        description="One short sentence on why this reads the way it does. Shown as a subtitle.",
    )


class ActionKind(StrEnum):
    OPEN_CALENDAR = "open_calendar"
    CREATE_EVENT = "create_event"
    SEND_EMAIL = "send_email"
    COPY_TO_CLIPBOARD = "copy_to_clipboard"
    SHOW_NOTES = "show_notes"
    RUN_TOOL = "run_tool"
    NONE = "none"


class SuggestedAction(BaseModel):
    """A one-tap next step surfaced next to the drafts."""

    kind: ActionKind = ActionKind.NONE
    label: str = ""
    payload: dict[str, Any] = Field(default_factory=dict)


class Understanding(BaseModel):
    """What the screen appears to be showing."""

    app: str | None = None
    user: str | None = Field(default=None, description="The keyboard owner (you).")
    sender: str | None = Field(default=None, description="Who sent the last message.")
    recipient: str | None = Field(default=None, description="Who you are replying to.")
    participants: list[str] = Field(default_factory=list)
    last_message: str = ""
    intent: Intent = Intent.REPLY
    tone: str = "neutral"
    urgency: float = Field(default=0.3, ge=0.0, le=1.0)
    detected_time: str | None = Field(
        default=None, description="A date/time mentioned in the thread, ISO-8601 if resolvable."
    )
    topics: list[str] = Field(default_factory=list)
    confidence: float = Field(default=0.5, ge=0.0, le=1.0)


class Suggestion(BaseModel):
    """A proactive card the keyboard shows above the keys."""

    id: str
    kind: Literal["meeting", "email", "deadline", "followup", "habit"] = "meeting"
    title: str
    subtitle: str = ""
    primary_action: SuggestedAction = Field(default_factory=SuggestedAction)
    expires_at: datetime | None = None


class MemoryHit(BaseModel):
    text: str
    score: float = 0.0
    source: str = "mem0"


# --------------------------------------------------------------------------- #
# Requests
# --------------------------------------------------------------------------- #


class DraftRequest(BaseModel):
    user_id: str = "demo"
    user_name: str | None = None
    style: Style = Style.AUTO
    app_hint: str | None = Field(default=None, description="e.g. 'WhatsApp', 'Gmail', 'Slack'")
    field_hint: str | None = Field(
        default=None,
        description="Trait of the focused text field: 'email', 'url', 'search' or 'send'.",
    )
    screen_text: str | None = Field(
        default=None,
        description="Text the keyboard can legitimately see: the field contents, or OCR of a screenshot.",
    )
    image_b64: str | None = Field(default=None, description="Base64 PNG/JPEG screenshot, no data: prefix.")
    thread_context: str | None = Field(default=None, description="Unsent text the user typed in the reply field.")
    variants: int = Field(default=3, ge=1, le=5)
    locale: str = "en-US"
    client_time: datetime | None = None
    # Local signals the app already has, so we do not re-ask the model.
    upcoming_event: str | None = None


class AgentRequest(BaseModel):
    """A spoken or typed instruction, plus what the keyboard can see."""

    user_id: str = "demo"
    user_name: str | None = None
    instruction: str = Field(min_length=1, max_length=2000)
    style: Style = Style.AUTO
    app_hint: str | None = None
    field_hint: str | None = None
    screen_text: str | None = None
    thread_context: str | None = None
    locale: str = "en-US"
    client_time: datetime | None = None


class VisionRequest(BaseModel):
    """A screenshot read request.

    Either source is enough. The image lets the model say who sent each message;
    the phone's own OCR text is the fallback when the image cannot be read.
    """

    user_id: str = "demo"
    image_b64: str | None = Field(
        default=None, description="Screenshot as base64 PNG or JPEG, no data: prefix."
    )
    app_hint: str | None = None
    ocr_text: str | None = Field(default=None, description="On-device Vision framework OCR, if available.")
    draft: DraftRequest | None = Field(
        default=None,
        description="Send this to get replies in the same request. Its screen_text is replaced by the read.",
    )

    @model_validator(mode="after")
    def _needs_one_source(self) -> "VisionRequest":
        if not (self.image_b64 or "").strip() and not (self.ocr_text or "").strip():
            raise ValueError("provide image_b64 or ocr_text")
        return self


class VoiceRequest(BaseModel):
    user_id: str = "demo"
    transcript: str
    style: Style = Style.CASUAL
    app_hint: str | None = None
    context: str | None = None


class ProactiveRequest(BaseModel):
    user_id: str = "demo"
    app_hint: str | None = None
    limit: int = Field(default=3, ge=1, le=10)


class ToolExecuteRequest(BaseModel):
    user_id: str = "demo"
    slug: str = Field(description="Composio tool slug, e.g. GMAIL_SEND_EMAIL")
    arguments: dict[str, Any] = Field(default_factory=dict)
    confirm: bool = Field(
        default=False,
        description="Must be true for irreversible actions. The client shows a sheet first.",
    )


class MemoryAddRequest(BaseModel):
    user_id: str = "demo"
    text: str
    metadata: dict[str, Any] = Field(default_factory=dict)


# --------------------------------------------------------------------------- #
# Responses
# --------------------------------------------------------------------------- #


class DraftResponse(BaseModel):
    protocol_version: int = PROTOCOL_VERSION
    request_id: str
    understanding: Understanding
    variants: list[Variant]
    suggested_action: SuggestedAction = Field(default_factory=SuggestedAction)
    proactive: list[Suggestion] = Field(default_factory=list)
    memory_used: list[MemoryHit] = Field(default_factory=list)
    engine: str = "heuristic"
    latency_ms: int = 0


class AgentStep(BaseModel):
    """One tool call the agent made, so the user can see what it did."""

    tool: str
    ok: bool = True
    summary: str = ""


class AgentResponse(BaseModel):
    protocol_version: int = PROTOCOL_VERSION
    request_id: str
    app: str | None = None
    app_category: str = "unknown"
    app_confidence: float = 0.0
    text: str = Field(default="", description="Exact text to type into the field. Empty when there is none.")
    say: str = Field(default="", description="One line for the user: what was done or what to know.")
    steps: list[AgentStep] = Field(default_factory=list)
    pending_action: SuggestedAction = Field(
        default_factory=SuggestedAction,
        description="An action that changes something and waits for the user's confirmation.",
    )
    engine: str = "heuristic"
    latency_ms: int = 0


class VisionResponse(BaseModel):
    protocol_version: int = PROTOCOL_VERSION
    understanding: Understanding
    screen_text: str
    redactions: list[str] = Field(
        default_factory=list, description="Things we stripped before sending anywhere, e.g. card numbers."
    )
    engine: str = "ocr"
    drafted: DraftResponse | None = None


class VoiceResponse(BaseModel):
    protocol_version: int = PROTOCOL_VERSION
    text: str
    alternates: list[str] = Field(default_factory=list)


class ProactiveResponse(BaseModel):
    protocol_version: int = PROTOCOL_VERSION
    suggestions: list[Suggestion]


class MemoryResponse(BaseModel):
    protocol_version: int = PROTOCOL_VERSION
    facts: list[MemoryHit]


class ToolExecuteResponse(BaseModel):
    protocol_version: int = PROTOCOL_VERSION
    ok: bool
    result: dict[str, Any] = Field(default_factory=dict)
    error: str | None = None
    requires_confirmation: bool = Field(
        default=False,
        description="True when the action was refused because it is irreversible and unconfirmed.",
    )


class HealthResponse(BaseModel):
    ok: bool = True
    protocol_version: int = PROTOCOL_VERSION
    engine: str = "heuristic"
    # Which model answered, e.g. "local:mlx-community/Qwen2.5-7B-Instruct-4bit".
    # Empty when the deployment runs without a model. Never a credential.
    model: str = ""
    integrations: str = "stub"
    memory: str = "local"
    version: str = "0.1.0"
