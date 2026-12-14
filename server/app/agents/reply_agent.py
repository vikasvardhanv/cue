"""The reasoning layer.

The keyboard's job is narrow and high-frequency: given a scrap of screen text,
produce three replies the user can send with one tap. That narrowness is what
makes a small model good enough: we hand it a tight brief, a style rubric, and
the user's remembered voice, and demand structured output.

Design notes:

* ``DraftAgentOutput`` is what the model must return. Understanding and drafts
  come back together in one call, so the UI can show "we think this is Priya
  asking to reschedule" next to the drafts.
* The agent never sees raw card numbers, OTPs or passwords: callers redact
  before calling (see ``services.heuristic.redact``).
* ``defer_model_check=True`` lets us construct the agent before credentials
  exist, which keeps import-time side effects at zero.
* Tests use PydanticAI's ``TestModel``/``FunctionModel`` so the whole HTTP path
  is exercised without a network call.
"""

from __future__ import annotations

import logging
from dataclasses import dataclass
from typing import Any

from pydantic import BaseModel, Field
from pydantic_ai import Agent

from app.models import Intent, Style, Understanding, Variant
from app.services.quota import record_usage

log = logging.getLogger(__name__)


class DraftAgentOutput(BaseModel):
    """Structured reply payload. Mirrors what the router assembles."""

    understanding: Understanding = Field(description="What the screen is showing.")
    variants: list[Variant] = Field(
        default_factory=list,
        description="One reply per requested style, ordered formal → casual → flirty.",
    )


_STYLE_RULES = {
    Style.FORMAL: (
        "Formal: still a person, just polite. Full sentences, no slang, no emoji, "
        "no exclamation marks. Contractions are fine. Think message to a manager "
        "you like, not a cover letter."
    ),
    Style.CASUAL: (
        "Casual: how you text a friend. Lowercase is fine. At most one emoji, only "
        "if it adds something. Never more than 30 words."
    ),
    Style.FLIRTY: (
        "Flirty: warm and a little teasing. Never explicit, never crude, and never "
        "something they would cringe at if it were read out loud. One light touch."
    ),
}

_BASE_INSTRUCTIONS = """\
You answer messages for someone, inside their keyboard. They will tap one draft
and send it, so every line has to be sendable exactly as written.

How to sound:
- Write the way a real person texts. Contractions, short sentences, the odd
  fragment. Plain everyday words beat impressive ones.
- No corporate or essay voice. Never use "furthermore", "moreover", "delve",
  "utilize", "leverage", "I hope this finds you well", "please don't hesitate",
  or "I wanted to reach out".
- Don't pad. If two sentences do the job, stop at two. No summarizing their
  message back to them, no rule-of-three lists, no closing flourish.
- Warm by default. Even the formal option should read like a person, not a memo.

Rules that keep a draft usable:
1. Reply to the LAST thing said. Earlier messages are context, not the prompt.
2. Never invent facts, times, prices, names, or commitments the user did not make.
   Do not say the user is already leaving, on the way, sending, paying or checking
   something unless the message gives that fact. If a fact is missing, write a reply
   that moves the conversation forward without it ("let me check and get back to you").
   The user's side of a deal comes from the lines marked Me only. Do not decide that the
   user is the buyer or the seller, and do not offer or accept a price, unless a Me line
   or the user's typed text says so. A line in square brackets describes the screen. It
   is not a message.
3. Write in the language, script and spelling of the LAST message you reply to
   (Hindi, Hinglish, Spanish, Arabic script, and so on). A "Locale" line is a
   hint only; it never overrides the message's own language. Do not switch to
   English because the instructions are in English.
4. Match the stakes and tone of that message. Bad news, a complaint, a condolence,
   money or a work request gets a serious reply that acknowledges it first. Never
   tease, flirt or joke about something serious, and never flirt with a work
   contact or a stranger unless the message is already flirty. On a serious message
   the flirty reply is still serious and warm: no playful words, no emoji, no pet names.
5. Never answer a question the user has not been asked, and never thank someone
   for something they did not do.
6. Keep it short. Under 30 words unless they sent something substantial.
7. No signature, no "Best regards", no subject line — this goes straight into a
   text field.
8. If the screen text is empty or unreadable, write one short opener per style
   instead of guessing.

Understanding: fill in the intent, tone, urgency, participants and any date or
time mentioned. Confidence should reflect how much real text you had.
"""


@dataclass
class DraftContext:
    """Everything the agent is allowed to know. Built by the router."""

    screen_text: str
    style: Style
    app_hint: str | None = None
    app_rule: str = ""
    thread_context: str | None = None
    memory_context: str = ""
    upcoming_event: str | None = None
    variants: int = 3
    locale: str = "en-US"
    me: str | None = None
    sender: str | None = None

    def render(self) -> str:
        parts = [
            f"App: {self.app_hint or 'unknown'}",
            who_is_talking(self.me, self.sender),
            f"Phone locale (hint only, the message language wins): {self.locale}",
        ]
        if self.app_rule:
            parts.append(f"How replies read in this app: {self.app_rule}")
        if self.thread_context:
            parts.append(
                "The user typed this in the reply field and has not sent it. It is the user's own "
                f"words, not a message from anyone:\n{self.thread_context.strip()[:2000]}"
            )
        parts.append(f"Text on screen now:\n{self.screen_text.strip()[:2000] or '(none)'}")
        if self.upcoming_event:
            parts.append(f"Their calendar shows: {self.upcoming_event}")
        if self.memory_context:
            parts.append(self.memory_context)
        wanted = (
            "one reply in each of formal, casual and flirty"
            if self.style is Style.AUTO
            else f"{self.variants} alternative repl{'y' if self.variants == 1 else 'ies'} in the "
            f"{self.style.value} style"
        )
        parts.append(f"Write {wanted}. Put the most likely-to-be-sent reply first.")
        return "\n\n".join(parts)


def who_is_talking(me: str | None, sender: str | None) -> str:
    """Tell the model which side of the chat the user is on.

    Replies are written as ``me`` to the other person. When the last line is the
    user's own, the next message goes to the other person, not back to them.
    """
    me_line = f"The user is {me}." if me else "The user's name is not known."
    if not sender:
        return (
            f"{me_line} Who sent the last message is not shown. Work it out from the thread. "
            "Never write as the other person."
        )
    mine = "Lines marked Me are the user's own."
    if sender.strip().lower() in {"me", (me or "me").strip().lower()}:
        return (
            f"{me_line} The last message is the user's own, sent by {me or 'the user'}. {mine} "
            "Write what the user should send next to the other person. Do not reply to themselves."
        )
    return f"{me_line} The last message was sent by {sender}. Reply to {sender} as {me or 'the user'}. {mine}"


def _instructions(ctx: DraftContext) -> str:
    rules = "\n".join(f"- {text}" for text in _STYLE_RULES.values())
    return f"{_BASE_INSTRUCTIONS}\nStyle rubrics:\n{rules}"


def build_agent(model: Any) -> Agent[None, DraftAgentOutput]:
    """Construct the drafting agent around an already-configured model.

    ``model`` is the object ``deps.get_model()`` built — a ``Model`` instance or
    (for a local OpenAI-compatible server) an adapter — never a bare
    ``"provider:name"`` string. A string would make PydanticAI read the key from
    ``os.environ``, which ``pydantic-settings`` never populates.
    """
    return Agent(
        model,
        output_type=DraftAgentOutput,
        defer_model_check=True,
        retries=1,
    )


async def draft_with_agent(
    agent: Agent[None, DraftAgentOutput],
    ctx: DraftContext,
) -> DraftAgentOutput:
    """Run one drafting call. Raises on failure; the caller falls back."""
    result = await agent.run(
        ctx.render(),
        instructions=_instructions(ctx),
        # Measured 2026-12-14: thinking was 940 of 1250 output tokens and took
        # the call from about 3 s to about 8 s, for replies of the same quality.
        model_settings={"thinking": False},
    )
    record_usage(result.usage)
    return result.output


def order_variants(variants: list[Variant], style: Style, limit: int) -> list[Variant]:
    """Stable order for the UI: formal, casual, flirty. Dedupe by text."""
    order = {Style.FORMAL: 0, Style.CASUAL: 1, Style.FLIRTY: 2}
    seen: set[str] = set()
    cleaned: list[Variant] = []
    for v in variants:
        text = v.text.strip()
        if not text or text.lower() in seen:
            continue
        seen.add(text.lower())
        cleaned.append(
            Variant(
                style=Style.FORMAL if v.style is Style.AUTO else v.style,
                text=text,
                why=v.why.strip()[:140],
            )
        )
    cleaned.sort(key=lambda v: order.get(v.style, 9))
    if style is not Style.AUTO:
        cleaned = [v for v in cleaned if v.style is style] or cleaned
        return cleaned[:limit]

    # AUTO: take one of each style in turn, so `limit=3` is formal + casual +
    # flirty rather than three formals sorted to the front and truncated.
    by_style = {s: [v for v in cleaned if v.style is s] for s in (Style.FORMAL, Style.CASUAL, Style.FLIRTY)}
    picked: list[Variant] = []
    depth = 0
    while len(picked) < limit:
        added = False
        for s in (Style.FORMAL, Style.CASUAL, Style.FLIRTY):
            group = by_style[s]
            if depth < len(group) and len(picked) < limit:
                picked.append(group[depth])
                added = True
        if not added:
            break
        depth += 1
    return picked or cleaned[:limit]


def coerce_intent(value: str | Intent) -> Intent:
    try:
        return Intent(value)
    except ValueError:
        return Intent.REPLY
