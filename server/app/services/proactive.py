"""Proactive cards: the keyboard knowing something before you ask.

The promise of Cue is that you never switch apps. That is only true if the
keyboard already has the thing you were about to go looking for: the meeting in
40 minutes, the email that has been waiting on you all morning, the proposal
that is due tomorrow.

This module turns calendar events and recent email into a short, ranked list of
``Suggestion`` cards. It is deliberately rule-based rather than model-driven:
the output is user-visible, time-sensitive and cheap to compute, and a wrong
card is worse than no card. A model is only used elsewhere, to draft the reply
the card offers.

Ranking rules of thumb:

* imminent beats later, and today beats tomorrow,
* something you must act on (a meeting, an unanswered email) beats
  something you merely might like (a habit nudge),
* never more than ``limit`` cards, and never more than two of one kind, so the
  bar stays scannable instead of becoming a feed.

Mika's proactive triage made the same call: append a notification to the
context rather than opening a task. We surface, the user decides.
"""

from __future__ import annotations

import hashlib
import logging
import re
from datetime import datetime, timedelta, timezone

from app.models import ActionKind, Suggestion, SuggestedAction
from app.services.integrations import CalendarEvent, EmailSummary, Integrations
from app.services.quota import user_ref

log = logging.getLogger("cue.route")

# Kinds we allow, and how many of each will ever survive ranking.
_MAX_PER_KIND = 2

_DEADLINE_RE = re.compile(
    r"\b(due|deadline|by (?:eod|cob|end of day|tomorrow|friday|monday)|"
    r"need (?:this|it) (?:by|before)|asap|urgent)\b",
    re.I,
)


def _clip(text: str, limit: int) -> str:
    """Shorten to ``limit`` characters at a word boundary, never mid-word."""
    text = " ".join(text.split())
    if len(text) <= limit:
        return text
    cut = text[:limit].rsplit(" ", 1)[0].rstrip(" ,;:-")
    return f"{cut}…"


def _display_name(sender: str) -> str:
    """'Priya Shah <priya@x.com>' -> 'Priya Shah'. A bare address stays as it is."""
    name = re.sub(r"\s*<[^>]*>\s*", "", sender).strip().strip('"')
    return name or sender.strip()


def _sid(*parts: str) -> str:
    """Stable id so the keyboard can dedupe across refreshes."""
    digest = hashlib.sha1("|".join(parts).encode("utf-8")).hexdigest()[:10]
    return f"sug_{digest}"


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _as_utc(dt: datetime) -> datetime:
    return dt.replace(tzinfo=timezone.utc) if dt.tzinfo is None else dt.astimezone(timezone.utc)


def _human_gap(start: datetime, now: datetime) -> str:
    delta = _as_utc(start) - now
    minutes = int(delta.total_seconds() // 60)
    if minutes < 1:
        return "starting now"
    if minutes < 60:
        return f"in {minutes} min"
    hours = minutes // 60
    if hours < 24:
        return f"in {hours}h"
    days = hours // 24
    return "tomorrow" if days == 1 else f"in {days} days"


def _attendee_phrase(event: CalendarEvent) -> str:
    names = [n for n in event.attendees if n]
    if not names:
        return ""
    if len(names) == 1:
        return f"with {names[0]}"
    if len(names) == 2:
        return f"with {names[0]} and {names[1]}"
    return f"with {names[0]} and {len(names) - 1} others"


def meeting_card(event: CalendarEvent, now: datetime) -> Suggestion:
    """A meeting card. Offers notes rather than trying to join the call."""
    when = _human_gap(event.start, now)
    people = _attendee_phrase(event)
    where = f" · {event.location}" if event.location else ""
    return Suggestion(
        id=_sid("meeting", event.title, event.start.isoformat()),
        kind="meeting",
        title=f"{event.title} {when}",
        subtitle=f"{people}{where}".strip(" ·") or event.location or "",
        primary_action=SuggestedAction(
            kind=ActionKind.SHOW_NOTES,
            label="Open notes",
            payload={
                "event": event.title,
                "attendees": event.attendees,
                "start": _as_utc(event.start).isoformat(),
                "notes_url": event.notes_url,
            },
        ),
        expires_at=_as_utc(event.start) + timedelta(minutes=30),
    )


def email_card(email: EmailSummary, now: datetime) -> Suggestion:
    """An unanswered email. The action is 'draft a reply', not 'open Gmail'."""
    deadline = bool(_DEADLINE_RE.search(f"{email.subject} {email.snippet}"))
    return Suggestion(
        id=_sid("email", email.sender, email.subject),
        kind="deadline" if deadline else "email",
        title=email.subject or f"Reply to {email.sender}",
        subtitle=f"{_display_name(email.sender)}: {_clip(email.snippet, 90)}".strip(": "),
        primary_action=SuggestedAction(
            kind=ActionKind.SEND_EMAIL,
            label="Draft reply" if not deadline else "Reply now",
            payload={
                "to": email.sender,
                "subject": email.subject,
                "snippet": email.snippet,
                "needs_reply": email.needs_reply,
            },
        ),
        expires_at=_as_utc(email.received) + timedelta(days=2),
    )


def _rank(card: Suggestion, now: datetime) -> tuple:
    """Sort key: kind weight first, then how soon it expires."""
    weight = {"meeting": 0, "deadline": 1, "email": 2, "followup": 3, "habit": 4}
    expires = card.expires_at or (_now() + timedelta(days=30))
    return (weight.get(card.kind, 9), _as_utc(expires) - now)


def rank(cards: list[Suggestion], limit: int, now: datetime | None = None) -> list[Suggestion]:
    """Order, cap per kind, then cap overall. Also drops already-expired cards."""
    now = now or _now()
    alive = [c for c in cards if not c.expires_at or _as_utc(c.expires_at) > now]
    alive.sort(key=lambda c: _rank(c, now))

    kept: list[Suggestion] = []
    seen_kind: dict[str, int] = {}
    seen_id: set[str] = set()
    for card in alive:
        if card.id in seen_id:
            continue
        if seen_kind.get(card.kind, 0) >= _MAX_PER_KIND:
            continue
        kept.append(card)
        seen_kind[card.kind] = seen_kind.get(card.kind, 0) + 1
        seen_id.add(card.id)
        if len(kept) >= limit:
            break
    return kept


async def build_suggestions(
    integrations: Integrations,
    *,
    user_id: str,
    limit: int = 3,
    hours: int = 48,
    app_hint: str | None = None,
) -> list[Suggestion]:
    """Gather calendar and email, turn them into cards, rank them.

    Both sources are best-effort: a failing integration must not empty the bar,
    so each is caught independently. ``app_hint`` currently only affects email
    priority (a mail app gets mail cards first) and is kept for future tuning.
    """
    now = _now()
    cards: list[Suggestion] = []
    failed = ""

    try:
        events = await integrations.upcoming_events(user_id, hours=hours)
    except Exception as exc:  # noqa: BLE001 - a broken integration must not break the bar
        events, failed = [], f"calendar:{type(exc).__name__}"
    for event in events:
        cards.append(meeting_card(event, now))

    try:
        emails = await integrations.recent_emails(user_id, limit=8)
    except Exception as exc:  # noqa: BLE001
        emails, failed = [], f"{failed},mail:{type(exc).__name__}".strip(",")
    for email in emails:
        if not (email.needs_reply or _DEADLINE_RE.search(f"{email.subject} {email.snippet}")):
            continue
        cards.append(email_card(email, now))

    ranked = rank(cards, limit, now)
    # Counts only. This line is how an empty Today card gets explained: nothing
    # fetched, everything filtered as bulk mail, or every card already expired.
    log.info(
        "route=proactive user=%s app=%s events=%d emails=%d mail_cards=%d shown=%d failed=%s",
        user_ref(user_id), (app_hint or "-").replace(" ", "_"), len(events), len(emails),
        sum(c.kind != "meeting" for c in cards), len(ranked), failed or "-",
    )

    # In a mail app the email card is the reason the user opened the keyboard.
    if app_hint and app_hint.lower() in {"gmail", "mail", "outlook", "spark", "superhuman"}:
        ranked.sort(key=lambda c: 0 if c.kind in {"email", "deadline"} else 1)
    return ranked
