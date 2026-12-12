"""Proactive cards: what the keyboard can offer before it is asked.

These assertions are deliberately literal. The bar is the one part of Cue the
user sees before typing anything, so a silently reworded title or a ranking
change is a product change, not an implementation detail.
"""

from __future__ import annotations

from datetime import datetime, timedelta, timezone

import pytest

from app.models import ActionKind, Suggestion
from app.services.integrations import CalendarEvent, EmailSummary, Integrations, StubIntegrations
from app.services.proactive import (
    _as_utc,
    _attendee_phrase,
    _clip,
    _display_name,
    _human_gap,
    _sid,
    build_suggestions,
    email_card,
    meeting_card,
    rank,
)

NOW = datetime(2026, 12, 10, 9, 0, tzinfo=timezone.utc)


def _event(**kwargs) -> CalendarEvent:
    defaults = dict(
        title="Investor sync",
        start=NOW + timedelta(hours=1),
        attendees=["Priya Raman", "Tom Whitfield"],
        location="Google Meet",
    )
    defaults.update(kwargs)
    return CalendarEvent(**defaults)


def _email(**kwargs) -> EmailSummary:
    defaults = dict(
        subject="Quick intro",
        sender="sam@northwind.io",
        snippet="Would love 15 minutes.",
        received=NOW - timedelta(hours=2),
        needs_reply=True,
    )
    defaults.update(kwargs)
    return EmailSummary(**defaults)


# --------------------------------------------------------------------------- #
# Time and people phrasing
# --------------------------------------------------------------------------- #


@pytest.mark.parametrize(
    ("delta", "expected"),
    [
        (timedelta(0), "starting now"),
        (timedelta(seconds=30), "starting now"),
        (timedelta(seconds=59), "starting now"),
        (timedelta(minutes=1), "in 1 min"),
        (timedelta(minutes=59), "in 59 min"),
        (timedelta(minutes=60), "in 1h"),
        (timedelta(minutes=90), "in 1h"),
        (timedelta(minutes=1441), "tomorrow"),
        (timedelta(hours=36), "tomorrow"),
        (timedelta(hours=48), "in 2 days"),
        (timedelta(days=7), "in 7 days"),
    ],
)
def test_human_gap_rounds_down_to_the_useful_unit(delta, expected):
    assert _human_gap(NOW + delta, NOW) == expected


def test_human_gap_treats_naive_times_as_utc():
    naive = datetime(2026, 12, 10, 10, 0)
    assert _human_gap(naive, NOW) == "in 1h"


@pytest.mark.parametrize(
    ("attendees", "expected"),
    [
        ([], ""),
        (["Maya Chen"], "with Maya Chen"),
        (["Priya Raman", "Tom Whitfield"], "with Priya Raman and Tom Whitfield"),
        (["A", "B", "C"], "with A and 2 others"),
        (["A", "B", "C", "D"], "with A and 3 others"),
    ],
)
def test_attendee_phrase_shrinks_a_crowd(attendees, expected):
    assert _attendee_phrase(_event(attendees=attendees)) == expected


def test_attendee_phrase_ignores_blank_names():
    assert _attendee_phrase(_event(attendees=["", "Maya Chen"])) == "with Maya Chen"


# --------------------------------------------------------------------------- #
# Card identity
# --------------------------------------------------------------------------- #


def test_sid_is_stable_and_oriented_for_deduping():
    first = _sid("meeting", "Investor sync", NOW.isoformat())
    assert first == _sid("meeting", "Investor sync", NOW.isoformat())
    assert first != _sid("meeting", "Design critique", NOW.isoformat())
    assert first.startswith("sug_")
    assert len(first) == len("sug_") + 10


def test_as_utc_assumes_utc_for_naive_values():
    assert _as_utc(datetime(2026, 12, 10, 9, 0)) == NOW
    assert _as_utc(NOW) == NOW


# --------------------------------------------------------------------------- #
# Cards
# --------------------------------------------------------------------------- #


def test_meeting_card_describes_the_meeting_and_offers_notes():
    card = meeting_card(_event(), NOW)
    assert card.kind == "meeting"
    assert card.title == "Investor sync in 1h"
    assert card.subtitle == "with Priya Raman and Tom Whitfield · Google Meet"
    assert card.primary_action.kind is ActionKind.SHOW_NOTES
    assert card.primary_action.label == "Open notes"
    assert card.primary_action.payload["event"] == "Investor sync"
    assert card.primary_action.payload["attendees"] == ["Priya Raman", "Tom Whitfield"]
    assert card.expires_at == NOW + timedelta(hours=1) + timedelta(minutes=30)


def test_meeting_card_falls_back_to_the_location_when_nobody_is_listed():
    card = meeting_card(_event(title="Dentist", attendees=[], location="Bridge St"), NOW)
    assert card.subtitle == "Bridge St"
    assert card.title == "Dentist in 1h"


def test_meeting_card_without_people_or_place_has_an_empty_subtitle():
    card = meeting_card(_event(attendees=[], location=None), NOW)
    assert card.subtitle == ""


def test_email_card_wants_a_reply_not_a_gmail_tab():
    card = email_card(_email(), NOW)
    assert card.kind == "email"
    assert card.title == "Quick intro"
    assert card.subtitle == (
        "sam@northwind.io: Would love 15 minutes."
    )
    assert card.primary_action.kind is ActionKind.SEND_EMAIL
    assert card.primary_action.label == "Draft reply"
    assert card.primary_action.payload["subject"] == "Quick intro"
    assert card.primary_action.payload["needs_reply"] is True
    assert card.expires_at == NOW - timedelta(hours=2) + timedelta(days=2)


@pytest.mark.parametrize(
    "fragment",
    ["need this by end of day", "deadline Friday", "this is urgent", "send asap", "due tomorrow"],
)
def test_email_card_promotes_anything_with_a_deadline(fragment):
    card = email_card(_email(subject="Deck", snippet=fragment), NOW)
    assert card.kind == "deadline"
    assert card.primary_action.label == "Reply now"


def test_email_card_truncates_a_long_snippet():
    card = email_card(_email(snippet="x" * 400), NOW)
    assert card.subtitle == f"sam@northwind.io: {'x' * 90}…"


def test_email_card_without_a_subject_names_the_sender():
    card = email_card(_email(subject=""), NOW)
    assert card.title == "Reply to sam@northwind.io"


# --------------------------------------------------------------------------- #
# Ranking
# --------------------------------------------------------------------------- #


def _card(cid: str, kind: str, *, expires_in: timedelta | None = timedelta(hours=1)) -> Suggestion:
    return Suggestion(
        id=cid,
        kind=kind,  # type: ignore[arg-type]
        title=cid,
        expires_at=None if expires_in is None else NOW + expires_in,
    )


def test_rank_puts_meetings_before_mail_regardless_of_expiry():
    cards = [_card("a-mail", "email"), _card("a-meet", "meeting")]
    assert [c.id for c in rank(cards, 10, NOW)] == ["a-meet", "a-mail"]


def test_rank_orders_within_a_kind_by_expiry():
    cards = [
        _card("later", "meeting", expires_in=timedelta(hours=5)),
        _card("sooner", "meeting", expires_in=timedelta(hours=1)),
    ]
    assert [c.id for c in rank(cards, 10, NOW)] == ["sooner", "later"]


def test_rank_drops_expired_cards():
    cards = [_card("gone", "meeting", expires_in=timedelta(minutes=-1)), _card("live", "meeting")]
    assert [c.id for c in rank(cards, 10, NOW)] == ["live"]


def test_rank_keeps_cards_with_no_expiry():
    cards = [_card("forever", "habit", expires_in=None)]
    assert [c.id for c in rank(cards, 10, NOW)] == ["forever"]


def test_rank_caps_each_kind_at_two():
    cards = [_card(f"m{i}", "meeting", expires_in=timedelta(hours=i + 1)) for i in range(5)]
    assert [c.id for c in rank(cards, 10, NOW)] == ["m0", "m1"]


def test_rank_dedupes_by_id():
    cards = [_card("same", "meeting"), _card("same", "meeting")]
    assert len(rank(cards, 10, NOW)) == 1


def test_rank_stops_at_the_limit():
    cards = [
        _card("m", "meeting"),
        _card("d", "deadline"),
        _card("e", "email"),
    ]
    assert [c.id for c in rank(cards, 2, NOW)] == ["m", "d"]


def test_rank_uses_now_when_none_is_passed():
    cards = [Suggestion(id="x", kind="meeting", title="x")]
    assert rank(cards, 3) == cards


# --------------------------------------------------------------------------- #
# build_suggestions against the fixtures
# --------------------------------------------------------------------------- #


async def test_build_suggestions_speaks_in_calendar_and_email():
    cards = await build_suggestions(StubIntegrations(), user_id="demo", limit=3)
    assert [c.kind for c in cards] == ["meeting", "meeting", "email"]
    first, second, third = cards
    assert first.title.startswith("Investor sync — Q1 metrics in ")
    assert first.subtitle == "with Priya Raman and Tom Whitfield · Google Meet"
    assert first.primary_action.label == "Open notes"
    assert second.title.startswith("Design critique in ")
    assert second.subtitle == "with Maya Chen · Zoom"
    assert third.title == "Quick intro"
    assert third.subtitle == (
        "sam@northwind.io: Would love 15 minutes next week to show you what we built."
    )
    assert third.primary_action.label == "Draft reply"


async def test_build_suggestions_respects_the_limit():
    cards = await build_suggestions(StubIntegrations(), user_id="demo", limit=1)
    assert len(cards) == 1
    assert cards[0].kind == "meeting"


async def test_build_suggestions_never_shows_more_than_two_email_cards():
    cards = await build_suggestions(StubIntegrations(), user_id="demo", limit=10)
    assert [c.kind for c in cards].count("email") == 2
    assert len(cards) == 4


async def test_build_suggestions_promotes_mail_in_a_mail_app():
    cards = await build_suggestions(
        StubIntegrations(), user_id="demo", limit=3, app_hint="Gmail"
    )
    assert [c.kind for c in cards] == ["email", "meeting", "meeting"]


@pytest.mark.parametrize("hint", ["mail", "Outlook", "spark", "SUPERHUMAN"])
async def test_every_mail_app_hint_reorders(hint):
    cards = await build_suggestions(
        StubIntegrations(), user_id="demo", limit=3, app_hint=hint
    )
    assert cards[0].kind == "email"


async def test_a_chat_app_hint_does_not_reorder():
    cards = await build_suggestions(
        StubIntegrations(), user_id="demo", limit=3, app_hint="WhatsApp"
    )
    assert cards[0].kind == "meeting"


async def test_build_suggestions_passes_the_window_to_the_calendar():
    seen: dict[str, int] = {}

    class Recording(StubIntegrations):
        async def upcoming_events(self, user_id, hours=24):
            seen["hours"] = hours
            return []

        async def recent_emails(self, user_id, limit=5):
            seen["limit"] = limit
            return []

    await build_suggestions(Recording(), user_id="demo", hours=6)
    assert seen == {"hours": 6, "limit": 8}


async def test_a_broken_integration_empties_no_more_than_itself(monkeypatch):
    # Pin the clock: cards are ranked by age, and a real-date run drifts past NOW.
    monkeypatch.setattr("app.services.proactive._now", lambda: NOW)
    class Broken(Integrations):
        name = "broken"

        async def upcoming_events(self, user_id, hours=24):
            raise RuntimeError("calendar down")

        async def recent_emails(self, user_id, limit=5):
            return [_email()]

        async def execute(self, user_id, slug, arguments):
            return {}

    cards = await build_suggestions(Broken(), user_id="demo", limit=3)
    assert [c.title for c in cards] == ["Quick intro"]


async def test_both_integrations_failing_yields_an_empty_bar():
    class Dead(Integrations):
        name = "dead"

        async def upcoming_events(self, user_id, hours=24):
            raise RuntimeError("down")

        async def recent_emails(self, user_id, limit=5):
            raise RuntimeError("down")

        async def execute(self, user_id, slug, arguments):
            return {}

    assert await build_suggestions(Dead(), user_id="demo") == []


def test_clip_ends_at_a_word_never_mid_word():
    text = "Take a minute to see the attached quarterly figures before Friday afternoon"
    clipped = _clip(text, 40)
    assert clipped.endswith("…")
    assert len(clipped) <= 41
    body = clipped[:-1]
    assert text.startswith(body)
    assert body.split()[-1] in text.split()


def test_clip_collapses_newlines_and_leaves_short_text_alone():
    assert _clip("Hi\n\nthere   friend", 90) == "Hi there friend"


def test_display_name_drops_the_address():
    assert _display_name("Priya Shah <priya@example.com>") == "Priya Shah"
    assert _display_name('"Sam" <sam@northwind.io>') == "Sam"
    assert _display_name("sam@northwind.io") == "sam@northwind.io"


def test_email_card_shows_a_name_and_a_whole_word_snippet():
    card = email_card(
        _email(sender="Priya Shah <priya@example.com>", snippet="Please review the contract " * 8),
        NOW,
    )
    assert card.subtitle.startswith("Priya Shah: Please review the contract")
    assert "<" not in card.subtitle and card.subtitle.endswith("…")


def test_only_people_who_wrote_to_us_need_a_reply():
    from app.services.integrations import _needs_reply

    person = {"sender": "Priya Shah <priya@example.com>", "labelIds": ["INBOX", "UNREAD"]}
    assert _needs_reply(person) is True
    assert _needs_reply({**person, "labelIds": ["INBOX", "SENT"]}) is False
    assert _needs_reply({**person, "labelIds": ["INBOX", "CATEGORY_PROMOTIONS"]}) is False
    assert _needs_reply({"sender": "Google <no-reply@accounts.google.com>", "labelIds": ["INBOX"]}) is False
    assert _needs_reply({"sender": "Composio <security@composio.dev>", "labelIds": ["INBOX"]}) is False
