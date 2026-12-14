"""Multi-app connectivity.

`ComposioIntegrations` uses Composio sessions so one authenticated user can
reach Gmail, Google Calendar, Slack, Notion, Linear and ~250 other toolkits
without us storing per-provider OAuth tokens.

`StubIntegrations` returns realistic fixtures so the keyboard's proactive bar
and the "send this email" action can be demoed before anyone connects an
account. The response shape is identical, so switching is a config change.
"""

from __future__ import annotations

import asyncio
import logging
import re
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from typing import Any

log = logging.getLogger(__name__)

# Senders that are machines, not people: they never need a reply.
_AUTOMATED_SENDER = re.compile(
    r"no-?reply|do-?not-?reply|notification|mailer-daemon|security|alert|accounts\.google", re.I
)
# Gmail's own bulk and marketing categories.
_BULK_LABELS = {"CATEGORY_PROMOTIONS", "CATEGORY_SOCIAL", "CATEGORY_UPDATES", "CATEGORY_FORUMS"}


def _needs_reply(message: dict[str, Any]) -> bool:
    """Inbox mail from a person that the user has not answered yet."""
    labels = set(message.get("labelIds") or [])
    if "SENT" in labels or labels & _BULK_LABELS:
        return False
    return not _AUTOMATED_SENDER.search(str(message.get("sender", "")))


def _received(message: dict[str, Any], fallback: datetime) -> datetime:
    """The time Gmail says the mail arrived. Falls back to now if it is missing."""
    raw = message.get("messageTimestamp")
    if not isinstance(raw, str):
        return fallback
    try:
        parsed = datetime.fromisoformat(raw.replace("Z", "+00:00"))
    except ValueError:
        return fallback
    return parsed if parsed.tzinfo else parsed.replace(tzinfo=timezone.utc)


@dataclass
class CalendarEvent:
    title: str
    start: datetime
    attendees: list[str]
    location: str | None = None
    notes_url: str | None = None

    def as_dict(self) -> dict[str, Any]:
        return {
            "title": self.title,
            "start": self.start.isoformat(),
            "attendees": self.attendees,
            "location": self.location,
        }


@dataclass
class EmailSummary:
    subject: str
    sender: str
    snippet: str
    received: datetime
    needs_reply: bool = False


class Integrations:
    name = "stub"

    async def upcoming_events(self, user_id: str, hours: int = 24) -> list[CalendarEvent]:
        raise NotImplementedError

    async def recent_emails(self, user_id: str, limit: int = 5) -> list[EmailSummary]:
        raise NotImplementedError

    async def execute(self, user_id: str, slug: str, arguments: dict) -> dict:
        raise NotImplementedError

    async def connect_url(self, user_id: str, toolkit: str) -> str | None:
        return None

    async def disconnect(self, user_id: str, toolkit: str) -> int:
        """Remove the user's accounts for one app. Returns how many were removed."""
        return 0


class NotConnected(Exception):
    """The user has not connected this app yet."""


def _raise_if_not_connected(exc: Exception, app: str) -> None:
    if "No connected account" in str(exc):
        raise NotConnected(f"{app} is not connected. The user can connect it in the Cue app, Connect tab.") from exc


class NoIntegrations(Integrations):
    """Nothing is connected. Reads are empty and actions fail with the reason,
    so a real user never sees fixture events presented as their own."""

    name = "none"
    reason = "This server has no Composio key yet, so apps cannot be connected."

    async def upcoming_events(self, user_id: str, hours: int = 24) -> list[CalendarEvent]:
        return []

    async def recent_emails(self, user_id: str, limit: int = 5) -> list[EmailSummary]:
        return []

    async def connected_toolkits(self, user_id: str) -> list[str]:
        return []

    async def execute(self, user_id: str, slug: str, arguments: dict) -> dict:
        return {"ok": False, "error": "No account is connected. Connect one in the Cue app."}


class StubIntegrations(Integrations):
    name = "stub"

    async def upcoming_events(self, user_id: str, hours: int = 24) -> list[CalendarEvent]:
        now = datetime.now(timezone.utc)
        # Anchored to the live clock, deliberately not rounded to the top of the
        # hour: rounding made the nearest event collapse to "starting now" in the
        # last minute of every hour, which is both a confusing demo and a flaky
        # test. Offsets stay fixed, so the gap the UI shows is stable.
        return [
            CalendarEvent(
                title="Investor sync — Q1 metrics",
                start=now + timedelta(hours=1),
                attendees=["Priya Raman", "Tom Whitfield"],
                location="Google Meet",
            ),
            CalendarEvent(
                title="Design critique",
                start=now + timedelta(hours=4, minutes=30),
                attendees=["Maya Chen"],
                location="Zoom",
            ),
            CalendarEvent(
                title="Dentist",
                start=now + timedelta(hours=26),
                attendees=[],
                location="Bridge St",
            ),
        ]

    async def recent_emails(self, user_id: str, limit: int = 5) -> list[EmailSummary]:
        now = datetime.now(timezone.utc)
        return [
            EmailSummary(
                subject="Re: contract redlines",
                sender="legal@acme.co",
                snippet="Two clauses left — can you confirm by Thursday?",
                received=now - timedelta(hours=2),
                needs_reply=True,
            ),
            EmailSummary(
                subject="Your flight to SFO",
                sender="no-reply@airline.com",
                snippet="Check-in opens 24h before departure.",
                received=now - timedelta(hours=6),
            ),
            EmailSummary(
                subject="Quick intro",
                sender="sam@northwind.io",
                snippet="Would love 15 minutes next week to show you what we built.",
                received=now - timedelta(hours=9),
                needs_reply=True,
            ),
        ][:limit]

    async def execute(self, user_id: str, slug: str, arguments: dict) -> dict:
        log.info("stub execute %s %s", slug, arguments)
        return {"ok": True, "stub": True, "slug": slug, "arguments": arguments}


class ComposioIntegrations(Integrations):
    name = "composio"

    def __init__(self, api_key: str, prefix: str = "cue_"):
        from composio import Composio

        self._prefix = prefix
        self._composio = Composio(api_key=api_key, max_retries=0, timeout=20)

    def _uid(self, user_id: str) -> str:
        return f"{self._prefix}{user_id}"

    async def _run(self, user_id: str, slug: str, arguments: dict) -> dict:
        """One tool call for one user, off the event loop (the SDK is blocking)."""
        res = await asyncio.to_thread(
            self._composio.tools.execute,
            slug,
            arguments,
            user_id=self._uid(user_id),
            dangerously_skip_version_check=True,
        )
        return res if isinstance(res, dict) else dict(res)

    async def upcoming_events(self, user_id: str, hours: int = 24) -> list[CalendarEvent]:
        now = datetime.now(timezone.utc)
        try:
            res = await self._run(
                user_id,
                "GOOGLECALENDAR_EVENTS_LIST",
                {
                    "calendarId": "primary",
                    "timeMin": now.isoformat(),
                    "timeMax": (now + timedelta(hours=hours)).isoformat(),
                    "singleEvents": True,
                    "orderBy": "startTime",
                    "maxResults": 10,
                },
            )
        except Exception as exc:  # network / auth / not connected
            _raise_if_not_connected(exc, "Google Calendar")
            log.warning("composio calendar failed: %s", exc)
            return []
        events: list[CalendarEvent] = []
        for item in (res or {}).get("data", {}).get("items", []) or []:
            start_raw = (item.get("start") or {}).get("dateTime") or (item.get("start") or {}).get("date")
            try:
                start = datetime.fromisoformat(start_raw.replace("Z", "+00:00")) if start_raw else now
            except (ValueError, AttributeError):
                start = now
            events.append(
                CalendarEvent(
                    title=item.get("summary", "Untitled"),
                    start=start,
                    attendees=[a.get("email", "") for a in item.get("attendees", []) or []],
                    location=item.get("location"),
                )
            )
        return events

    async def recent_emails(self, user_id: str, limit: int = 5) -> list[EmailSummary]:
        try:
            res = await self._run(user_id, "GMAIL_FETCH_EMAILS", {"max_results": limit, "label_ids": ["INBOX"]})
        except Exception as exc:
            _raise_if_not_connected(exc, "Gmail")
            log.warning("composio gmail failed: %s", exc)
            return []
        out: list[EmailSummary] = []
        now = datetime.now(timezone.utc)
        for m in (res or {}).get("data", {}).get("messages", []) or []:
            out.append(
                EmailSummary(
                    subject=m.get("subject", "(no subject)"),
                    sender=m.get("sender", ""),
                    snippet=" ".join(str(m.get("messageText", "")).split())[:200],
                    received=_received(m, now),
                    needs_reply=_needs_reply(m),
                )
            )
        return out

    async def execute(self, user_id: str, slug: str, arguments: dict) -> dict:
        return await self._run(user_id, slug, arguments)

    async def connected_toolkits(self, user_id: str) -> list[str]:
        """Toolkit slugs with an ACTIVE connected account for this user."""
        res = await asyncio.to_thread(
            self._composio.connected_accounts.list,
            user_ids=[self._uid(user_id)],
            statuses=["ACTIVE"],
        )
        slugs: list[str] = []
        for item in getattr(res, "items", None) or []:
            d = item.model_dump() if hasattr(item, "model_dump") else dict(item)
            slug = (d.get("toolkit") or {}).get("slug") or d.get("toolkit_slug")
            if slug and slug not in slugs:
                slugs.append(slug)
        return slugs

    async def disconnect(self, user_id: str, toolkit: str) -> int:
        res = await asyncio.to_thread(
            self._composio.connected_accounts.list,
            user_ids=[self._uid(user_id)],
            toolkit_slugs=[toolkit],
        )
        removed = 0
        for item in getattr(res, "items", None) or []:
            d = item.model_dump() if hasattr(item, "model_dump") else dict(item)
            slug = (d.get("toolkit") or {}).get("slug") or d.get("toolkit_slug")
            # Checked again here: a filter the API ignored must not remove another app.
            if slug == toolkit and d.get("id"):
                await asyncio.to_thread(self._composio.connected_accounts.delete, d["id"])
                removed += 1
        return removed

    async def connect_url(self, user_id: str, toolkit: str) -> str | None:
        try:
            req = self._composio.toolkits.authorize(user_id=self._uid(user_id), toolkit=toolkit)
            return getattr(req, "redirect_url", None) or getattr(req, "url", None)
        except Exception as exc:
            log.warning("composio authorize failed: %s", exc)
            self.last_error = f"{type(exc).__name__}: {str(exc)[:200]}"
            return None
