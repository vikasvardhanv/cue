"""The monthly model cap, the 429 it returns, and the route log line."""

from __future__ import annotations

import logging

import pytest

from app.deps import reset_deps
from app.services import quota
from app.services.quota import QuotaExceeded, reserve


@pytest.fixture(autouse=True)
def fresh_counts(monkeypatch):
    monkeypatch.setenv("CUE_MONTHLY_MODEL_CAP", "2")
    monkeypatch.delenv("DATABASE_URL", raising=False)
    quota._memory_counts.clear()
    reset_deps()
    yield
    quota._memory_counts.clear()
    reset_deps()


async def test_the_cap_stops_the_third_call_and_counts_only_allowed_calls():
    assert await reserve("u1") == 1
    assert await reserve("u1") == 2
    with pytest.raises(QuotaExceeded) as exc:
        await reserve("u1")
    assert (exc.value.used, exc.value.cap) == (2, 2)
    assert await reserve("u2") == 1  # each user has their own count


def test_draft_route_answers_429_at_the_cap(client, monkeypatch):
    import app.routers.draft as draft_router

    monkeypatch.setattr(draft_router, "get_model", lambda: object())

    async def fake_draft(req, **kwargs):
        from app.models import DraftResponse
        from app.models import Understanding

        return DraftResponse(request_id="r", understanding=Understanding(), variants=[], engine="llm")

    monkeypatch.setattr(draft_router, "draft", fake_draft)
    assert client.post("/draft", json={"screen_text": "hi", "user_id": "u9"}).status_code == 200
    assert client.post("/draft", json={"screen_text": "hi", "user_id": "u9"}).status_code == 200
    blocked = client.post("/draft", json={"screen_text": "hi", "user_id": "u9"})
    assert blocked.status_code == 429
    assert "Monthly AI limit reached" in blocked.json()["detail"]


def test_route_log_names_the_route_and_hides_the_user_id(caplog):
    caplog.set_level(logging.INFO, logger="cue.route")
    quota.log_route(
        route="tools", request_id="abc", user_id="raw-user-42", model="anthropic:claude-haiku-5-5",
        used=3, cap=2000, usage=quota.Usage(input_tokens=10, output_tokens=5), started=0.0, outcome="llm",
    )
    line = caplog.records[-1].getMessage()
    assert caplog.records[-1].name == "cue.route"
    assert line.startswith("route=tools req=abc user=h:")
    assert "used=3/2000 in=10 out=5" in line and "outcome=llm" in line
    assert "raw-user-42" not in line


def test_route_log_carries_the_request_shape_and_skips_empty_fields(caplog):
    caplog.set_level(logging.INFO, logger="cue.route")
    quota.log_route(
        route="draft", request_id="abc", user_id="u", model="m", used=1, cap=2000,
        usage=quota.Usage(), started=0.0, outcome="llm",
        app="Apple Mail", field=None, last_from="them", screen_chars=412,
    )
    line = caplog.records[-1].getMessage()
    assert line.endswith("outcome=llm app=Apple_Mail last_from=them screen_chars=412")
