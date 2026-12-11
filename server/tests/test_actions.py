"""The execution chokepoint: what may run, what must ask, what is refused."""

from __future__ import annotations

import pytest

from app.services.actions import Decision, classify, execute, is_irreversible
from app.services.integrations import Integrations, StubIntegrations


@pytest.mark.parametrize(
    "slug",
    [
        "GMAIL_SEND_EMAIL",
        "SEND_MESSAGE",
        "create_event",
        "DELETE_FILE",
        "PAY_INVOICE",
        "SLACK_POST_MESSAGE",
        "NOTION_UPDATE_PAGE",
        "GITHUB_CREATE_ISSUE",
    ],
)
def test_irreversible_slugs_are_recognised(slug):
    assert is_irreversible(slug) is True


@pytest.mark.parametrize(
    "slug",
    ["gmail_list_messages", "GET_THING", "SEARCH_CONTACTS", "FETCH_THREAD", ""],
)
def test_reads_and_unknowns_are_not_irreversible(slug):
    assert is_irreversible(slug) is False


def test_irreversible_verb_wins_over_a_read_only_prefix_is_false():
    # A create can never be excused by a read prefix, and a read can never be
    # upgraded to a write: the read list short-circuits first.
    assert is_irreversible("LIST_AND_DELETE") is False


def test_classify_refuses_an_empty_slug():
    decision = classify("", confirm=False)
    assert decision == Decision(allowed=False, reason="empty tool slug")
    assert decision.requires_confirmation is False


def test_classify_holds_an_irreversible_action_for_confirmation():
    decision = classify("SEND_EMAIL", confirm=False)
    assert decision.allowed is False
    assert decision.requires_confirmation is True
    assert decision.reason == "SEND_EMAIL is irreversible and needs explicit confirmation"


def test_classify_allows_an_irreversible_action_once_confirmed():
    assert classify("SEND_EMAIL", confirm=True) == Decision(allowed=True)


def test_classify_allows_a_read_action_without_confirmation():
    assert classify("LIST_EMAILS", confirm=False) == Decision(allowed=True)


async def test_execute_refuses_an_unconfirmed_send_without_touching_the_provider():
    res = await execute(
        StubIntegrations(),
        user_id="demo",
        slug="SEND_EMAIL",
        arguments={"to": "a@b.co"},
        confirm=False,
    )
    assert res.ok is False
    assert res.requires_confirmation is True
    assert res.result == {}
    assert res.error == "SEND_EMAIL is irreversible and needs explicit confirmation"


async def test_execute_runs_a_confirmed_send_through_the_provider():
    res = await execute(
        StubIntegrations(),
        user_id="demo",
        slug="SEND_EMAIL",
        arguments={"to": "a@b.co", "body": "hello"},
        confirm=True,
    )
    assert res.ok is True
    assert res.requires_confirmation is False
    assert res.result == {
        "ok": True,
        "stub": True,
        "slug": "SEND_EMAIL",
        "arguments": {"to": "a@b.co", "body": "hello"},
    }


async def test_execute_reads_a_tool_without_confirmation():
    res = await execute(
        StubIntegrations(), user_id="demo", slug="LIST_EMAILS", arguments={}, confirm=False
    )
    assert res.ok is True
    assert res.result["slug"] == "LIST_EMAILS"


async def test_execute_reports_an_empty_slug():
    res = await execute(StubIntegrations(), user_id="demo", slug="", arguments={}, confirm=False)
    assert res.ok is False
    assert res.error == "empty tool slug"
    assert res.requires_confirmation is False


async def test_execute_turns_provider_errors_into_a_response_not_a_crash():
    class Broken(Integrations):
        async def execute(self, user_id: str, slug: str, arguments: dict) -> dict:
            raise RuntimeError("provider down")

    res = await execute(Broken(), user_id="demo", slug="LIST_EMAILS", arguments={}, confirm=False)
    assert res.ok is False
    assert res.error == "RuntimeError: provider down"
    assert res.requires_confirmation is False
