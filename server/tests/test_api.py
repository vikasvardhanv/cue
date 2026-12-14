"""The HTTP surface, as the keyboard actually meets it.

These tests are the contract the Swift client is written against: exact paths,
exact status codes, exact failure shapes. Where a client would branch — a 422
versus an empty draft, a refused tool versus an error, an open server versus a
locked one — the branch is asserted here rather than discovered on device.
"""

from __future__ import annotations

from app.deps import reset_deps

ALLOWED_KINDS = {"meeting", "email", "deadline", "followup", "habit"}


# --------------------------------------------------------------------------- #
# Discovery
# --------------------------------------------------------------------------- #


def test_root_redirects_to_health(client):
    res = client.get("/")
    assert res.status_code == 307
    assert res.headers["location"] == "/health"


def test_health_reports_the_deployment_it_is_running(client):
    res = client.get("/health")
    assert res.status_code == 200
    assert res.json() == {
        "ok": True,
        "protocol_version": 1,
        "engine": "heuristic",
        "model": "",
        "integrations": "stub",
        "memory": "local",
        "version": "0.1.0",
    }


def test_capabilities_describe_what_this_build_can_do(client):
    res = client.get("/capabilities")
    assert res.status_code == 200
    body = res.json()
    assert set(body) == {
        "protocol_version",
        "engine",
        "model",
        "llm",
        "vision",
        "voice",
        "integrations",
        "integration_connect",
        "memory",
        "auth_required",
    }
    assert body["protocol_version"] == 1
    assert body["engine"] == "heuristic"
    assert body["llm"] is False
    assert body["voice"] is True  # shaping is local; recognition is on-device
    assert body["auth_required"] is False


# --------------------------------------------------------------------------- #
# Drafting
# --------------------------------------------------------------------------- #


def test_draft_answers_with_three_styled_variants_and_no_model(client):
    res = client.post(
        "/draft",
        json={
            "screen_text": "Priya: Can we meet Thursday at 3pm?",
            "app_hint": "WhatsApp",
            "style": "auto",
        },
    )
    assert res.status_code == 200
    body = res.json()
    assert body["protocol_version"] == 1
    assert body["engine"] == "heuristic"
    assert body["request_id"].startswith("req_")
    assert body["latency_ms"] >= 0
    assert [v["style"] for v in body["variants"]] == ["formal", "casual", "flirty"]
    assert all(v["text"].strip() for v in body["variants"])
    assert body["understanding"]["app"] == "WhatsApp"


def test_draft_with_an_empty_body_still_answers(client):
    res = client.post("/draft", json={})
    assert res.status_code == 200
    assert res.json()["variants"]


def test_draft_rejects_more_than_five_variants(client):
    res = client.post("/draft", json={"variants": 99})
    assert res.status_code == 422
    detail = res.json()["detail"]
    assert detail[0]["loc"] == ["body", "variants"]
    assert "less than or equal to 5" in detail[0]["msg"]


def test_draft_never_leaks_a_card_number_into_its_understanding(client):
    res = client.post("/draft", json={"screen_text": "card 4111111111111111 expires 09/29"})
    assert res.status_code == 200
    assert "4111111111111111" not in res.text


# --------------------------------------------------------------------------- #
# Voice
# --------------------------------------------------------------------------- #


def test_voice_polishes_hesitations_without_calling_a_model(client):
    res = client.post("/voice", json={"transcript": "um so i think we should uh go ahead"})
    assert res.status_code == 200
    body = res.json()
    assert body["protocol_version"] == 1
    # Shaping never invents punctuation: dictation lands exactly as spoken, so a
    # mid-sentence insert cannot gain a stray full stop. Measured behaviour.
    assert body["text"] == "So I think we should go ahead"
    assert body["alternates"] == []


def test_voice_requires_a_transcript(client):
    res = client.post("/voice", json={})
    assert res.status_code == 422
    assert res.json()["detail"][0]["loc"] == ["body", "transcript"]


# --------------------------------------------------------------------------- #
# Vision
# --------------------------------------------------------------------------- #


def test_vision_reads_the_text_the_phone_already_recognised(client):
    res = client.post("/vision", json={"ocr_text": "card 4111111111111111\nyour code: 123456"})
    assert res.status_code == 200
    body = res.json()
    assert body["engine"] == "ocr"
    assert body["screen_text"] == "card [card]\nyour [code]"
    assert body["redactions"] == ["[card]", "[code]"]


def test_vision_writes_replies_in_the_same_request(client):
    res = client.post(
        "/vision",
        json={"ocr_text": "Sam: are you free for lunch tomorrow?", "draft": {"user_id": "t", "screen_text": "ignored"}},
    )
    assert res.status_code == 200
    body = res.json()
    assert body["drafted"]["variants"]
    assert client.post("/vision", json={"ocr_text": "Sam: lunch tomorrow?"}).json()["drafted"] is None


def test_vision_requires_an_image_when_there_is_no_ocr_text(client):
    res = client.post("/vision", json={"app_hint": "WhatsApp"})
    assert res.status_code == 422
    detail = res.json()["detail"]
    assert detail[0]["loc"] == ["body"]
    assert "image_b64" in detail[0]["msg"]


def test_vision_without_a_body_is_a_body_error(client):
    res = client.post("/vision")
    assert res.status_code == 422
    assert res.json()["detail"][0]["loc"] == ["body"]


def test_vision_is_post_only(client):
    assert client.get("/vision").status_code == 405


# --------------------------------------------------------------------------- #
# Proactive cards
# --------------------------------------------------------------------------- #


def test_proactive_returns_at_most_the_requested_number_of_cards(client):
    res = client.post("/proactive", json={"limit": 2})
    assert res.status_code == 200
    cards = res.json()["suggestions"]
    assert 0 < len(cards) <= 2
    assert {c["kind"] for c in cards} <= ALLOWED_KINDS
    assert all(c["id"].startswith("sug_") for c in cards)


def test_proactive_is_post_only(client):
    assert client.get("/proactive").status_code == 405


def test_proactive_rejects_a_limit_above_ten(client):
    res = client.post("/proactive", json={"limit": 11})
    assert res.status_code == 422
    assert "less than or equal to 10" in res.json()["detail"][0]["msg"]


# --------------------------------------------------------------------------- #
# Memory
# --------------------------------------------------------------------------- #


def test_memory_round_trips_an_explicit_fact(client):
    added = client.post("/memory", json={"text": "  My name is Priya  "})
    assert added.status_code == 200
    facts = added.json()["facts"]
    assert [f["text"] for f in facts] == ["My name is Priya"]
    assert facts[0]["source"] == "local"

    listed = client.get("/memory")
    assert listed.status_code == 200
    assert [f["text"] for f in listed.json()["facts"]] == ["My name is Priya"]


def test_memory_candidate_reports_whether_capture_would_keep_a_sentence(client):
    kept = client.get("/memory/candidate", params={"text": "My name is Priya"})
    assert kept.status_code == 200
    assert kept.json() == {"keep": True}

    dropped = client.get("/memory/candidate", params={"text": "the weather is nice"})
    assert dropped.json() == {"keep": False}


def test_memory_limit_is_bounded(client):
    res = client.get("/memory", params={"limit": 0})
    assert res.status_code == 422
    assert res.json()["detail"][0]["loc"] == ["query", "limit"]


# --------------------------------------------------------------------------- #
# Tools: the confirmation chokepoint
# --------------------------------------------------------------------------- #


def test_an_irreversible_tool_is_refused_until_the_user_confirms(client):
    res = client.post(
        "/tools/execute",
        json={"slug": "GMAIL_SEND_EMAIL", "arguments": {"to": "sam@northwind.io"}},
    )
    assert res.status_code == 200
    body = res.json()
    assert body["ok"] is False
    assert body["requires_confirmation"] is True
    assert body["error"] == "GMAIL_SEND_EMAIL is irreversible and needs explicit confirmation"


def test_a_confirmed_irreversible_tool_runs(client):
    res = client.post(
        "/tools/execute",
        json={"slug": "GMAIL_SEND_EMAIL", "arguments": {"to": "sam@northwind.io"}, "confirm": True},
    )
    assert res.status_code == 200
    body = res.json()
    assert body["ok"] is True
    assert body["requires_confirmation"] is False


def test_a_read_only_tool_runs_without_confirmation(client):
    res = client.post("/tools/execute", json={"slug": "GMAIL_FETCH_EMAILS"})
    assert res.status_code == 200
    body = res.json()
    assert body["ok"] is True
    assert body["result"]["stub"] is True


def test_an_empty_tool_slug_is_refused(client):
    res = client.post("/tools/execute", json={"slug": "   "})
    assert res.status_code == 200
    body = res.json()
    assert body["ok"] is False
    assert body["error"] == "empty tool slug"


def test_there_is_no_tool_catalog_endpoint(client):
    assert client.get("/tools/catalog").status_code == 404


# --------------------------------------------------------------------------- #
# The optional door lock
# --------------------------------------------------------------------------- #


def test_a_configured_key_closes_every_router(client, monkeypatch):
    monkeypatch.setenv("CUE_API_KEY", "s3cret")
    reset_deps()

    denied = client.post("/draft", json={})
    assert denied.status_code == 401
    assert denied.json()["detail"] == "missing or invalid X-Cadence-Key"

    wrong = client.get("/health", headers={"X-Cadence-Key": "nope"})
    assert wrong.status_code == 401

    allowed = client.get("/health", headers={"X-Cadence-Key": "s3cret"})
    assert allowed.status_code == 200
    assert allowed.json()["ok"] is True


def test_capabilities_stays_open_even_when_a_key_is_configured(client, monkeypatch):
    monkeypatch.setenv("CUE_API_KEY", "s3cret")
    reset_deps()

    res = client.get("/capabilities")
    assert res.status_code == 200
    assert res.json()["auth_required"] is True


def test_memory_forget_removes_one_saved_fact(client):
    client.post("/memory", json={"text": "I prefer short replies"})
    client.post("/memory", json={"text": "My manager is Dana"})
    res = client.post("/memory/forget", json={"text": "I prefer short replies"})
    assert res.status_code == 200
    texts = [f["text"] for f in res.json()["facts"]]
    assert "I prefer short replies" not in texts and "My manager is Dana" in texts


def test_disconnect_without_composio_reports_the_reason(client):
    res = client.post("/disconnect", json={"user_id": "u1", "toolkit": "gmail"})
    assert res.status_code == 200
    assert res.json()["connected"] == []
