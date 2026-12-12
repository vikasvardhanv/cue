"""Deterministic reply engine.

This is not a toy fallback: it is the always-available path. When the model is
unreachable (no key, no signal, rate limit, keyboard on airplane mode) the
keyboard must still produce something the user can send in one tap.

Everything here is pure and side-effect free, which makes it trivially testable.
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone

from app.models import Intent, Style, SuggestedAction, ActionKind, Understanding, Variant

# --------------------------------------------------------------------------- #
# Signals
# --------------------------------------------------------------------------- #

_WEEKDAYS = (
    "monday",
    "tuesday",
    "wednesday",
    "thursday",
    "friday",
    "saturday",
    "sunday",
)
_TIME_RE = re.compile(
    r"\b(\d{1,2})(?::(\d{2}))?\s*(am|pm|a\.m\.|p\.m\.)\b|\b(\d{1,2}):(\d{2})\b", re.IGNORECASE
)
_SCHEDULE_WORDS = re.compile(
    r"\b(meet|meeting|call|sync|standup|stand-up|catch up|lunch|coffee|dinner|"
    r"free|available|availability|calendar|invite|zoom|teams|schedule|book|slot)\b",
    re.IGNORECASE,
)
_THANKS_WORDS = re.compile(r"\b(thanks|thank you|thx|appreciate it|appreciate that|cheers)\b", re.I)
_APOLOGY_WORDS = re.compile(r"\b(sorry|apolog\w*|my bad|my fault)\b", re.I)
_GREETING_WORDS = re.compile(r"^(hi|hey|hello|morning|afternoon|evening|yo|hola)\b", re.I)
_FOLLOWUP_WORDS = re.compile(
    r"\b(follow(ing)? up|any update|circling back|bumping|checking in|still waiting|"
    r"have you had a chance)\b",
    re.I,
)
_DECLINE_WORDS = re.compile(
    r"\b(can'?t|cannot|won'?t be able|not able|unfortunately|conflict|double[- ]booked)\b", re.I
)
_QUESTION_START = re.compile(
    r"^(what|when|where|who|why|how|can|could|would|will|do|does|did|is|are|should|any)\b", re.I
)
_YES_NO = re.compile(r"\b(yes|yep|yeah|sure|sounds good|works for me|perfect|deal|ok|okay)\b", re.I)

_NAME_RE = re.compile(r"^(?:hi|hey|hello|dear)?\s*([A-Z][a-z]{1,20})\b[,:]?")
_SPEAKER_RE = re.compile(r"^\s*([A-Z][\w .'\-]{0,24}?)\s*:\s*(.+)$")

# Redaction: never ship these to a third-party model.
_SECRET_PATTERNS = [
    (re.compile(r"\b(?:\d[ -]*?){13,19}\b"), "[card]"),
    (re.compile(r"\b\d{3}-\d{2}-\d{4}\b"), "[ssn]"),
    (re.compile(r"\b(?:password|passwd|pwd)\s*[:=]\s*\S+", re.I), "[password]"),
    (re.compile(r"\b(?:otp|code)\s*[:=]?\s*\d{4,8}\b", re.I), "[code]"),
    (re.compile(r"\bBearer\s+[A-Za-z0-9\-._~+/]+=*"), "[token]"),
]


def redact(text: str) -> tuple[str, list[str]]:
    """Strip things that must never leave the device or the server."""
    found: list[str] = []
    out = text
    for pattern, replacement in _SECRET_PATTERNS:
        if pattern.search(out):
            found.append(replacement)
            out = pattern.sub(replacement, out)
    return out, found


@dataclass
class Signals:
    last_message: str = ""
    speaker: str | None = None
    user: str | None = None
    sender: str | None = None
    recipient: str | None = None
    has_question: bool = False
    scheduling: bool = False
    thanks: bool = False
    apology: bool = False
    greeting: bool = False
    followup: bool = False
    decline: bool = False
    yes_no: bool = False
    time_phrase: str | None = None
    weekday: str | None = None
    name: str | None = None
    topics: list[str] = field(default_factory=list)
    participants: list[str] = field(default_factory=list)
    word_count: int = 0


def analyse(
    screen_text: str | None,
    app_hint: str | None = None,
    user_name: str | None = None,
) -> Signals:
    text = (screen_text or "").strip()
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
    last = lines[-1] if lines else ""

    speaker = None
    m = _SPEAKER_RE.match(last)
    if m:
        speaker, last = m.group(1).strip(), m.group(2).strip()

    # Collect every speaker named on the screen (not only the last line) so we
    # can tell who is who before building the Signals object.
    seen = {p for p in (speaker,) if p}
    participants: list[str] = []
    if speaker:
        participants.append(speaker)
        seen.add(speaker)
    for ln in lines:
        m = _SPEAKER_RE.match(ln)
        if m:
            name = m.group(1).strip()
            if name and name not in seen:
                participants.append(name)
                seen.add(name)

    # Who is who: user = keyboard owner, sender = last speaker, recipient = the
    # other person in the conversation (a participant who isn't the user).
    user = user_name
    sender = speaker
    recipient = None
    if speaker and speaker != user:
        recipient = speaker
    else:
        others = [p for p in participants if p != user]
        if others:
            recipient = others[0]

    sig = Signals(
        last_message=last,
        speaker=speaker,
        user=user,
        sender=sender,
        recipient=recipient,
        participants=participants,
        word_count=len(last.split()),
    )
    sig.has_question = last.endswith("?") or bool(_QUESTION_START.match(last))
    sig.scheduling = bool(_SCHEDULE_WORDS.search(last))
    sig.thanks = bool(_THANKS_WORDS.search(last))
    sig.apology = bool(_APOLOGY_WORDS.search(last))
    sig.greeting = bool(_GREETING_WORDS.match(last))
    sig.followup = bool(_FOLLOWUP_WORDS.search(last))
    sig.decline = bool(_DECLINE_WORDS.search(last))
    sig.yes_no = bool(_YES_NO.search(last))

    tm = _TIME_RE.search(last)
    if tm:
        sig.time_phrase = tm.group(0).strip()
    for day in _WEEKDAYS:
        if re.search(rf"\b{day}\b", last, re.I):
            sig.weekday = day.capitalize()
            break
    if re.search(r"\btomorrow\b", last, re.I):
        sig.weekday = sig.weekday or "Tomorrow"
    if re.search(r"\btoday\b", last, re.I):
        sig.weekday = sig.weekday or "Today"

    if sig.speaker:
        sig.name = _greeting_of(sig.speaker)
    else:
        nm = _NAME_RE.match(last)
        if nm and nm.group(1).lower() not in {"the", "this", "that", "hi", "hey", "hello"}:
            sig.name = nm.group(1)

    topic_map = {
        "budget": r"budget|cost|price|invoice|quote",
        "hiring": r"hiring|interview|candidate|offer letter|role",
        "launch": r"launch|release|ship|go[- ]live|deploy",
        "contract": r"contract|agreement|terms|msa|nda|sign",
        "design": r"design|mockup|figma|wireframe|ui",
        "travel": r"flight|hotel|trip|travel|airport",
        "health": r"doctor|appointment|clinic|dentist",
    }
    for topic, pattern in topic_map.items():
        if re.search(pattern, text, re.I):
            sig.topics.append(topic)
    return sig


def _greeting_of(speaker: str) -> str | None:
    first = speaker.split()[0] if speaker else ""
    return first if first and first[0].isupper() and len(first) < 20 else None


# --------------------------------------------------------------------------- #
# Understanding
# --------------------------------------------------------------------------- #


def infer_understanding(sig: Signals, app_hint: str | None) -> Understanding:
    if sig.scheduling:
        intent = Intent.SCHEDULE
    elif sig.followup:
        intent = Intent.FOLLOW_UP
    elif sig.decline:
        intent = Intent.DECLINE
    elif sig.thanks:
        intent = Intent.ACKNOWLEDGE
    elif sig.has_question:
        intent = Intent.ANSWER_QUESTION
    elif sig.last_message:
        intent = Intent.REPLY
    else:
        intent = Intent.UNKNOWN

    urgency = 0.3
    if sig.has_question:
        urgency += 0.2
    if sig.followup:
        urgency += 0.2
    if sig.scheduling and (sig.weekday or sig.time_phrase):
        urgency += 0.2

    tone = "neutral"
    if sig.thanks or sig.greeting:
        tone = "warm"
    if sig.decline or sig.apology:
        tone = "careful"
    if sig.has_question and not sig.greeting:
        tone = "direct"

    return Understanding(
        app=app_hint,
        user=sig.user,
        sender=sig.sender,
        recipient=sig.recipient,
        participants=[p for p in (sig.speaker, sig.name) if p]
        + [p for p in sig.participants if p and p not in (sig.speaker, sig.name)],
        last_message=sig.last_message,
        intent=intent,
        tone=tone,
        urgency=round(min(urgency, 1.0), 2),
        detected_time=sig.time_phrase,
        topics=sig.topics,
        confidence=0.62 if sig.last_message else 0.2,
    )


# --------------------------------------------------------------------------- #
# Composition
# --------------------------------------------------------------------------- #


def _when(sig: Signals) -> str:
    """Human phrasing of the proposed slot, e.g. 'Thu 10:00'."""
    parts = [p for p in (sig.weekday, sig.time_phrase) if p]
    return " ".join(parts) if parts else ""


def _slot(sig: Signals) -> str:
    when = _when(sig)
    return f" {when}" if when else ""


_TEMPLATES: dict[Style, dict[Intent, list[str]]] = {
    Style.FORMAL: {
        Intent.SCHEDULE: [
            "That works for me{slot}. I'll send a calendar invite shortly.",
            "Happy to confirm{slot}. I'll keep 30 minutes blocked for it.",
            "Noted — {slot} suits me. Shall I share an agenda beforehand?",
        ],
        Intent.ANSWER_QUESTION: [
            "Good question — let me confirm and come back to you today.",
            "Thanks for flagging this. My initial view is yes, and I'll confirm the details shortly.",
            "I'll check and revert with a precise answer by end of day.",
        ],
        Intent.FOLLOW_UP: [
            "Thanks for following up. I'm on it and will have an update for you today.",
            "Appreciate the nudge — expect a substantive reply from me within the day.",
            "Still in progress on my side. I'll send a status update this afternoon.",
        ],
        Intent.DECLINE: [
            "I'm not able to make that time, I'm afraid. Would an alternative later this week work?",
            "Unfortunately that clashes for me. Could we look at another slot?",
            "I'll have to decline that one, but I'd welcome finding an alternative.",
        ],
        Intent.ACKNOWLEDGE: [
            "Thank you — much appreciated.",
            "Noted, thank you. I'll take it from here.",
            "Thanks for the note. Consider it handled.",
        ],
        Intent.REPLY: [
            "Understood — thanks for the note. I'll follow up if anything needs clarifying.",
            "Thank you for sending this across. I'll review and revert.",
            "Received. I'll come back to you shortly.",
        ],
        Intent.UNKNOWN: ["Thanks for your message. How can I help?"],
    },
    Style.CASUAL: {
        Intent.SCHEDULE: [
            "yep{slot} works for me — send the invite 👍",
            "works for me{slot}. i'll be there.",
            "{slot} is good. coffee's on me.",
        ],
        Intent.ANSWER_QUESTION: [
            "good q — let me check and get back to you in a bit",
            "pretty sure the answer's yes, just double-checking and i'll confirm",
            "let me look and come back to you today",
        ],
        Intent.FOLLOW_UP: [
            "on it! should have something for you later today",
            "yeah sorry, buried — will send an update this afternoon",
            "still working through it, will circle back today",
        ],
        Intent.DECLINE: [
            "ah can't make that one — what about later in the week?",
            "that's a no from me unfortunately, but i'm flexible another day",
            "clashes with something — can we shift it?",
        ],
        Intent.ACKNOWLEDGE: ["thanks! appreciate it 🙏", "nice one, thank you", "cheers — got it"],
        Intent.REPLY: [
            "got it, thanks!",
            "cool, noted 👍",
            "makes sense — thanks for the heads up",
        ],
        Intent.UNKNOWN: ["hey! what's up?"],
    },
    Style.FLIRTY: {
        Intent.SCHEDULE: [
            "{slot} works — I'll be the one pretending not to be early 😌",
            "I'm in{slot}. Try not to make it too obvious you're excited.",
            "book it{slot} — I promise to behave. mostly.",
        ],
        Intent.ANSWER_QUESTION: [
            "you ask the good questions. let me check and get back to you.",
            "yes — but ask me again in person and I'll give you the long answer 😏",
            "hold that thought, I'll come back with something clever",
        ],
        Intent.FOLLOW_UP: [
            "impatient already? I like it. update coming today.",
            "you miss me that much? it's nearly ready.",
            "fair nudge — you'll have it this afternoon. worth the wait, promise.",
        ],
        Intent.DECLINE: [
            "can't make it — but I'd say yes to almost any other time",
            "that one's a no. try again and I might be nicer about it.",
            "busy then. steal me for another slot?",
        ],
        Intent.ACKNOWLEDGE: [
            "you're welcome — you can owe me one 😉",
            "anytime. I'll collect on that favour later.",
            "that's what I'm here for. mostly.",
        ],
        Intent.REPLY: [
            "noted — and I'm choosing to read that as flattering 😌",
            "you've got my attention. go on.",
            "interesting. tell me more when you have a minute.",
        ],
        Intent.UNKNOWN: ["well hello there 👀"],
    },
}


def compose(
    sig: Signals,
    style: Style,
    understanding: Understanding,
    count: int = 3,
) -> list[Variant]:
    styles = [Style.FORMAL, Style.CASUAL, Style.FLIRTY] if style is Style.AUTO else [style]
    slot = _slot(sig)
    # Every person named anywhere on the screen counts as context, not only the
    # last speaker — a reply should reflect the whole conversation, not just its tail.
    participants = list(dict.fromkeys(
        [p for p in [sig.speaker, sig.name] if p] + [p for p in sig.participants if p]
    ))
    topics = list(dict.fromkeys(sig.topics))
    banks: dict[Style, list[Variant]] = {}
    for st in styles:
        bank = _TEMPLATES[st]
        options = bank.get(understanding.intent) or bank[Intent.REPLY]
        built: list[Variant] = []
        for template in options[:count]:
            text = template.format(slot=slot)
            if participants and understanding.intent in (
                Intent.SCHEDULE,
                Intent.ANSWER_QUESTION,
                Intent.ACKNOWLEDGE,
                Intent.REPLY,
                Intent.FOLLOW_UP,
            ):
                text = f"{participants[0]}, {text[0].lower()}{text[1:]}"
            built.append(Variant(style=st, text=_tidy(text), why=_why(st, understanding.intent)))
        banks[st] = built

    if style is not Style.AUTO:
        return banks[style][: max(count, 1)]

    # AUTO: one of each style first, then each style's second choice, and so on.
    # Interleaving matters. The UI shows three chips and the user expects one
    # formal, one casual, one flirty — not three formals. Any later ordering
    # step truncates, so the mix has to be right at the source.
    out: list[Variant] = []
    for depth in range(max(count, 1)):
        for st in styles:
            if depth < len(banks[st]):
                out.append(banks[st][depth])
    return out


def _tidy(text: str) -> str:
    text = re.sub(r"\s+", " ", text).strip()
    return text


_WHY = {
    Style.FORMAL: {
        Intent.SCHEDULE: "Confirms the time and closes the loop with a next step.",
        Intent.ANSWER_QUESTION: "Buys time without guessing.",
        Intent.FOLLOW_UP: "Acknowledges the chase and commits to a deadline.",
        Intent.DECLINE: "Declines clearly and offers an alternative.",
        Intent.ACKNOWLEDGE: "Short and professional.",
        Intent.REPLY: "Neutral acknowledgement.",
        Intent.UNKNOWN: "Open-ended opener.",
    },
    Style.CASUAL: {
        Intent.SCHEDULE: "Agrees in the way people actually text.",
        Intent.ANSWER_QUESTION: "Honest 'let me check' without sounding stiff.",
        Intent.FOLLOW_UP: "Owns the delay lightly.",
        Intent.DECLINE: "Says no without friction.",
        Intent.ACKNOWLEDGE: "One line, warm.",
        Intent.REPLY: "Brief, human.",
        Intent.UNKNOWN: "Friendly opener.",
    },
    Style.FLIRTY: {
        Intent.SCHEDULE: "Accepts but adds a little charge.",
        Intent.ANSWER_QUESTION: "Deflects with charm instead of a guess.",
        Intent.FOLLOW_UP: "Turns the nudge into banter.",
        Intent.DECLINE: "A no that leaves the door open.",
        Intent.ACKNOWLEDGE: "Playful thanks.",
        Intent.REPLY: "Invites the conversation onward.",
        Intent.UNKNOWN: "Opens with personality.",
    },
}


def _why(style: Style, intent: Intent) -> str:
    return _WHY.get(style, {}).get(intent, "")


# --------------------------------------------------------------------------- #
# Suggested action
# --------------------------------------------------------------------------- #


def suggest_action(sig: Signals, understanding: Understanding) -> SuggestedAction:
    if understanding.intent is Intent.SCHEDULE:
        when = _when(sig) or "next week"
        return SuggestedAction(
            kind=ActionKind.CREATE_EVENT,
            label=f"Add {when} to calendar",
            payload={
                "title": "Meeting",
                "when_text": when,
                "duration_minutes": 30,
                "with": sig.speaker or "",
            },
        )
    if understanding.intent is Intent.FOLLOW_UP:
        return SuggestedAction(
            kind=ActionKind.SHOW_NOTES,
            label="Pull up this thread",
            payload={"query": sig.topics[0] if sig.topics else "follow up"},
        )
    return SuggestedAction(kind=ActionKind.NONE)


def next_occurrence(weekday: str, time_phrase: str | None, now: datetime | None = None) -> datetime:
    """Resolve 'Thursday 10:00' to a naive datetime. Used for the calendar chip."""
    now = now or datetime.now(timezone.utc)
    target = None
    wd = weekday.lower()
    if wd in _WEEKDAYS:
        idx = _WEEKDAYS.index(wd)
        days_ahead = (idx - now.weekday()) % 7 or 7
        target = now + timedelta(days=days_ahead)
    elif wd == "tomorrow":
        target = now + timedelta(days=1)
    elif wd == "today":
        target = now
    else:
        target = now + timedelta(days=1)

    hour, minute = 10, 0
    if time_phrase:
        m = _TIME_RE.search(time_phrase)
        if m:
            if m.group(1):
                hour = int(m.group(1))
                minute = int(m.group(2) or 0)
                if m.group(3).lower().startswith("p") and hour < 12:
                    hour += 12
            elif m.group(4):
                hour = int(m.group(4))
                minute = int(m.group(5) or 0)
    return target.replace(hour=hour, minute=minute, second=0, microsecond=0)
