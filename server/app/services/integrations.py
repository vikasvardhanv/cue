"""Multi-app connectivity.

`ComposioIntegrations` uses Composio sessions so one authenticated user can
reach Gmail, Google Calendar, Slack, Notion, Linear and ~250 other toolkits
without us storing per-provider OAuth tokens.

`StubIntegrations` returns realistic fixtures so the keyboard's proactive bar
and the "send this email" action can be demoed before anyone connects an
account. The response shape is identical, so switching is a config change.
"""

from __future__ import annotations

import logging
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from typing import Any

log = logging.getLogger(__name__)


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
        self._composio = Composio(api_key=api_key)

    def _uid(self, user_id: str) -> str:
        return f"{self._prefix}{user_id}"

    def _session(self, user_id: str):
        return self._composio.create(
            user_id=self._uid(user_id),
            toolkits=["gmail", "googlecalendar"],
        )

    async def upcoming_events(self, user_id: str, hours: int = 24) -> list[CalendarEvent]:
        now = datetime.now(timezone.utc)
        try:
            session = self._session(user_id)
            res = session.execute(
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
            session = self._session(user_id)
            res = session.execute("GMAIL_FETCH_EMAILS", {"max_results": limit, "label_ids": ["INBOX"]})
        except Exception as exc:
            log.warning("composio gmail failed: %s", exc)
            return []
        out: list[EmailSummary] = []
        now = datetime.now(timezone.utc)
        for m in (res or {}).get("data", {}).get("messages", []) or []:
            out.append(
                EmailSummary(
                    subject=m.get("subject", "(no subject)"),
                    sender=m.get("sender", ""),
                    snippet=m.get("messageText", "")[:200],
                    received=now,
                    needs_reply=not m.get("labelIds", []).__contains__("SENT"),
                )
            )
        return out

    async def execute(self, user_id: str, slug: str, arguments: dict) -> dict:
        session = self._session(user_id)
        res = session.execute(slug, arguments)
        return res if isinstance(res, dict) else {"result": res}

    async def connect_url(self, user_id: str, toolkit: str) -> str | None:
        try:
            req = self._composio.toolkits.authorize(user_id=self._uid(user_id), toolkit=toolkit)
            return getattr(req, "redirect_url", None) or getattr(req, "url", None)
        except Exception as exc:
            log.warning("composio authorize failed: %s", exc)
            return None
