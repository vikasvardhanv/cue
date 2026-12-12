"""One reply request, from raw screen text to sendable drafts.

This is the whole product in a function. The order matters:

1. **Redact first.** Card numbers, OTPs and passwords are stripped before the
   text is analysed, embedded in a memory query, or handed to a model.
2. **Understand cheaply.** The rule engine reads intent, tone, urgency, a
   mentioned date and the participants. That understanding is useful on its own
   (the UI shows it) and it is the fallback when no model is configured.
3. **Recall.** Memory provides the user's voice and standing facts; it is
   scored locally so a slow network call can never block a keystroke.
4. **Draft.** If a model is available it writes the replies; if it is not, or
   if it fails, the template engine answers. Either way the user gets three
   variants, ordered formal → casual → flirty.
5. **Suggest one next step.** Adding the meeting to a calendar, pulling up a
   thread. Never more than one, so the bar stays quiet.

The ``engine`` field in the response tells the client which path ran, including
``heuristic-fallback`` when the model was configured but errored. That honesty
is deliberate: it stops a degraded answer from looking like a good one.
"""

from __future__ import annotations

import logging
import time

from app.agents.reply_agent import (
    DraftContext,
    build_agent,
    coerce_intent,
    draft_with_agent,
    order_variants,
)
from app.config import get_settings
from app.models import DraftRequest, DraftResponse, Style, Variant
from app.services.appdetect import detect_app
from app.services.heuristic import analyse, compose, infer_understanding, redact, suggest_action
from app.services.memory import MemoryBackend, build_memory_context
from app.services.proactive import build_suggestions
from app.services.vision import read_screen

log = logging.getLogger(__name__)


def _merge_understanding(base, model_understanding):
    """Prefer the model's reading, but keep anything it left blank."""
    if model_understanding is None:
        return base
    merged = model_understanding.model_copy(deep=True)
    merged.intent = coerce_intent(merged.intent)
    merged.app = merged.app or base.app
    merged.user = merged.user or base.user
    merged.sender = merged.sender or base.sender
    merged.recipient = merged.recipient or base.recipient
    merged.participants = merged.participants or base.participants
    merged.last_message = merged.last_message or base.last_message
    merged.topics = merged.topics or base.topics
    merged.detected_time = merged.detected_time or base.detected_time
    merged.tone = merged.tone or base.tone
    merged.confidence = round(max(float(merged.confidence or 0.0), 0.0), 2)
    return merged


async def draft(
    req: DraftRequest,
    *,
    memory: MemoryBackend,
    integrations,
    model: object | None,
    suggest_proactive: bool = True,
) -> DraftResponse:
    started = time.perf_counter()
    request_id = f"req_{int(time.time() * 1000):x}"

    # ---- 1. What are we even looking at? -------------------------------- #
    screen_text = req.screen_text or ""
    if not screen_text.strip() and req.image_b64:
        vision = await read_screen(image_b64=req.image_b64, app_hint=req.app_hint, model=model)
        screen_text = vision.screen_text

    clean_screen, screen_redactions = redact(screen_text)
    clean_thread, thread_redactions = redact(req.thread_context or "")

    # The client's hint wins; otherwise the screen's own chrome names the app.
    app_ctx = detect_app(clean_screen, req.app_hint, req.field_hint)
    app_name = app_ctx.name
    sig = analyse(clean_screen, app_name, user_name=get_settings().user_name)
    understanding = infer_understanding(sig, app_name)
    if req.upcoming_event:
        # A live calendar signal measurably improves scheduling drafts.
        understanding.confidence = round(min(1.0, understanding.confidence + 0.1), 2)

    # ---- 2. Who is this user? ------------------------------------------- #
    query = f"{clean_screen}\n{clean_thread}\n{app_name or ''}".strip()
    try:
        hits = await memory.search(req.user_id, query, limit=5) if query else []
    except Exception as exc:  # noqa: BLE001 - memory is a bonus, not a dependency
        log.info("memory search failed: %s", exc)
        hits = []
    memory_context = build_memory_context(hits)

    # ---- 3. Draft ------------------------------------------------------- #
    engine = "heuristic"
    variants: list[Variant] = []

    if model is not None:
        ctx = DraftContext(
            screen_text=clean_screen,
            style=req.style,
            app_hint=app_name,
            app_rule=app_ctx.rule,
            thread_context=clean_thread or None,
            memory_context=memory_context,
            upcoming_event=req.upcoming_event,
            variants=req.variants,
            locale=req.locale,
        )
        try:
            output = await draft_with_agent(build_agent(model), ctx)
            understanding = _merge_understanding(understanding, output.understanding)
            variants = output.variants
            engine = "llm"
        except Exception as exc:  # noqa: BLE001 - a bad model call must not fail the request
            # Name the real failure in the log so a misconfigured key is visible
            # instead of hiding behind a generic "fallback".
            log.warning("model drafting failed, falling back: %s: %s", type(exc).__name__, exc)
            engine = "heuristic-fallback"

    if not variants:
        variants = compose(sig, req.style, understanding, count=req.variants)
        if not clean_screen.strip() and not variants:
            variants = _openers(req.style)

    variants = order_variants(variants, req.style, req.variants) or _openers(req.style)
    if engine == "llm" and len(variants) < min(req.variants, 3) and req.style is Style.AUTO:
        # The model under-delivered; fill the gaps from the template bank rather
        # than showing the user two options where the UI expects three.
        have = {v.style for v in variants}
        for extra in compose(sig, req.style, understanding, count=req.variants):
            if extra.style not in have:
                variants.append(extra)
                have.add(extra.style)
        variants = order_variants(variants, req.style, req.variants)

    # ---- 4. One next step ----------------------------------------------- #
    action = suggest_action(sig, understanding)

    proactive = []
    if suggest_proactive:
        try:
            proactive = await build_suggestions(
                integrations, user_id=req.user_id, limit=2, hours=24, app_hint=app_name
            )
        except Exception as exc:  # noqa: BLE001
            log.info("proactive build failed: %s", exc)

    latency = int((time.perf_counter() - started) * 1000)
    if screen_redactions or thread_redactions:
        # Useful in logs; the client does not render it, but ops needs to know
        # redaction is live rather than assumed.
        log.info("redacted %s", screen_redactions + thread_redactions)

    return DraftResponse(
        request_id=request_id,
        understanding=understanding,
        variants=variants,
        suggested_action=action,
        proactive=proactive,
        memory_used=hits,
        engine=engine,
        latency_ms=latency,
    )


def _openers(style: Style) -> list[Variant]:
    """Last resort: the screen was empty. Offer openers, never invented facts."""
    if style is Style.FORMAL:
        return [Variant(style=Style.FORMAL, text="Hi — do you have a moment to chat?", why="Safe opener.")]
    if style is Style.FLIRTY:
        return [Variant(style=Style.FLIRTY, text="Hey you. What are you up to?", why="Warm opener.")]
    return [Variant(style=Style.CASUAL, text="hey, what's up?", why="Safe opener.")]
