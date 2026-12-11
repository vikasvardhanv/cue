"""The deterministic engine: redaction, signals, understanding, composition."""

from __future__ import annotations

from datetime import datetime, timezone

from app.models import ActionKind, Intent, Style
from app.services.heuristic import (
    _greeting_of,
    _when,
    analyse,
    compose,
    infer_understanding,
    next_occurrence,
    redact,
    suggest_action,
)


# --------------------------------------------------------------------------- #
# Redaction
# --------------------------------------------------------------------------- #


def test_redact_card_number():
    assert redact("card 4111111111111111") == ("card [card]", ["[card]"])


def test_redact_spaced_card_number():
    assert redact("card 4111 1111 1111 1111") == ("card [card]", ["[card]"])


def test_redact_ssn():
    assert redact("ssn 123-45-6789") == ("ssn [ssn]", ["[ssn]"])


def test_redact_password_swallows_value():
    assert redact("password: hunter2") == ("[password]", ["[password]"])


def test_redact_otp_code():
    assert redact("your code: 123456") == ("your [code]", ["[code]"])


def test_redact_bearer_token():
    assert redact("Authorization: Bearer abc.def-123") == ("Authorization: [token]", ["[token]"])


def test_redact_multiple_secrets_in_order():
    text, found = redact("4111111111111111 password: xyz")
    assert text == "[card] [password]"
    assert found == ["[card]", "[password]"]


def test_redact_leaves_plain_text_alone():
    assert redact("nothing secret here") == ("nothing secret here", [])


# --------------------------------------------------------------------------- #
# Signals
# --------------------------------------------------------------------------- #


def test_speaker_and_slot_are_read_from_the_last_line():
    sig = analyse("Priya: Can we meet Thursday at 3pm?")
    assert sig.speaker == "Priya"
    assert sig.name == "Priya"
    assert sig.last_message == "Can we meet Thursday at 3pm?"
    assert sig.weekday == "Thursday"
    assert sig.time_phrase == "3pm"
    assert sig.has_question is True
    assert sig.scheduling is True
    assert sig.word_count == 6
    assert _when(sig) == "Thursday 3pm"


def test_topics_scan_the_whole_screen_not_just_the_last_line():
    sig = analyse("kickoff: the budget is approved\nCan we meet Thursday at 3pm?")
    assert sig.topics == ["budget"]


def test_participants_span_the_whole_screen_not_just_the_last_line():
    sig = analyse("Maya: hi\nPriya: Can we meet Thursday at 3pm?")
    u = infer_understanding(sig, None)
    assert u.participants == ["Priya", "Priya", "Maya"]


def test_single_line_screen_keeps_the_measured_participant_shape():
    sig = analyse("Priya: Can we meet Thursday at 3pm?")
    u = infer_understanding(sig, None)
    assert u.participants == ["Priya", "Priya"]


def test_name_falls_back_to_first_word_and_skips_common_openers():
    assert analyse("Please send it tomorrow").name == "Please"
    assert analyse("Can you confirm?").name == "Can"
    assert analyse("Any update on this?").name == "Any"
    assert analyse("The report is ready").name is None
    assert analyse("Hey Sam, how are you?").name is None


def test_greeting_of():
    assert _greeting_of("Priya Raman") == "Priya"
    assert _greeting_of("priya") is None
    assert _greeting_of("") is None
    assert _greeting_of("Ab") == "Ab"


def test_empty_screen_has_no_signals():
    sig = analyse("")
    assert sig.last_message == ""
    assert sig.has_question is False
    assert sig.topics == []


# --------------------------------------------------------------------------- #
# Understanding
# --------------------------------------------------------------------------- #


def test_schedule_understanding_matches_the_measured_shape():
    sig = analyse("Priya: Can we meet Thursday at 3pm?")
    u = infer_understanding(sig, "imessage")
    assert u.intent is Intent.SCHEDULE
    assert u.tone == "direct"
    assert u.urgency == 0.7
    assert u.confidence == 0.62
    assert u.participants == ["Priya", "Priya"]
    assert u.app == "imessage"
    assert u.detected_time == "3pm"


def test_thanks_is_acknowledged_warmly():
    u = infer_understanding(analyse("Priya: Thanks so much!"), None)
    assert u.intent is Intent.ACKNOWLEDGE
    assert u.tone == "warm"
    assert u.urgency == 0.3


def test_apology_reads_as_careful_not_angry():
    u = infer_understanding(analyse("Oops sorry about that"), None)
    assert u.tone == "careful"
    assert u.intent is Intent.REPLY


def test_follow_up_beats_a_bare_question():
    u = infer_understanding(analyse("Any update on this?"), None)
    assert u.intent is Intent.FOLLOW_UP
    assert u.tone == "direct"
    assert u.urgency == 0.7


def test_greeting_keeps_a_question_warm():
    u = infer_understanding(analyse("Hey Sam, how are you?"), None)
    assert u.intent is Intent.ANSWER_QUESTION
    assert u.tone == "warm"


def test_plain_statement_is_a_reply_with_no_participants():
    u = infer_understanding(analyse("The report is ready"), None)
    assert u.intent is Intent.REPLY
    assert u.tone == "neutral"
    assert u.participants == []


def test_empty_screen_is_unknown_with_low_confidence():
    u = infer_understanding(analyse(""), None)
    assert u.intent is Intent.UNKNOWN
    assert u.confidence == 0.2
    assert u.urgency == 0.3


# --------------------------------------------------------------------------- #
# Composition
# --------------------------------------------------------------------------- #


def test_auto_style_returns_formal_then_casual_then_flirty():
    sig = analyse("Priya: Can we meet Thursday at 3pm?")
    u = infer_understanding(sig, None)
    variants = compose(sig, Style.AUTO, u, count=3)
    assert len(variants) == 9
    assert [v.style for v in variants[:3]] == [Style.FORMAL, Style.CASUAL, Style.FLIRTY]
    assert [v.text for v in variants[:3]] == [
        "Priya, that works for me Thursday 3pm. I'll send a calendar invite shortly.",
        "Priya, yep Thursday 3pm works for me — send the invite 👍",
        "Priya, Thursday 3pm works — I'll be the one pretending not to be early 😌",
    ]


def test_single_style_returns_only_that_style():
    sig = analyse("Priya: Can we meet Thursday at 3pm?")
    u = infer_understanding(sig, None)
    variants = compose(sig, Style.FORMAL, u, count=3)
    assert len(variants) == 3
    assert {v.style for v in variants} == {Style.FORMAL}


def test_empty_screen_produces_the_unknown_opener():
    sig = analyse("")
    u = infer_understanding(sig, None)
    variants = compose(sig, Style.FORMAL, u, count=3)
    assert [v.text for v in variants] == ["Thanks for your message. How can I help?"]


def test_named_reply_and_acknowledge_get_the_sender_prefix():
    sig = analyse("Priya: send me the file")
    u = infer_understanding(sig, None)
    assert u.intent is Intent.REPLY
    formal = [v for v in compose(sig, Style.FORMAL, u, count=1) if v.style is Style.FORMAL][0]
    assert formal.text.startswith("Priya, ")

    sig = analyse("Priya: Thanks so much!")
    u = infer_understanding(sig, None)
    assert u.intent is Intent.ACKNOWLEDGE
    casual = [v for v in compose(sig, Style.CASUAL, u, count=1) if v.style is Style.CASUAL][0]
    assert casual.text.startswith("Priya, ")


def test_why_lines_explain_the_choice():
    sig = analyse("Priya: Can we meet Thursday at 3pm?")
    u = infer_understanding(sig, None)
    why = {v.style: v.why for v in compose(sig, Style.AUTO, u, count=1)}
    assert why[Style.FORMAL] == "Confirms the time and closes the loop with a next step."
    assert why[Style.CASUAL] == "Agrees in the way people actually text."
    assert why[Style.FLIRTY] == "Accepts but adds a little charge."


def test_unknown_intent_why_lines():
    u = infer_understanding(analyse(""), None)
    why = {v.style: v.why for v in compose(analyse(""), Style.AUTO, u, count=1)}
    assert why[Style.FORMAL] == "Open-ended opener."
    assert why[Style.CASUAL] == "Friendly opener."
    assert why[Style.FLIRTY] == "Opens with personality."


# --------------------------------------------------------------------------- #
# Suggested action
# --------------------------------------------------------------------------- #


def test_schedule_suggests_a_calendar_event():
    sig = analyse("Priya: Can we meet Thursday at 3pm?")
    action = suggest_action(sig, infer_understanding(sig, None))
    assert action.kind is ActionKind.CREATE_EVENT
    assert action.label == "Add Thursday 3pm to calendar"
    assert action.payload["when_text"] == "Thursday 3pm"
    assert action.payload["duration_minutes"] == 30
    assert action.payload["with"] == "Priya"


def test_follow_up_suggests_the_thread():
    sig = analyse("Any update on this?")
    action = suggest_action(sig, infer_understanding(sig, None))
    assert action.kind is ActionKind.SHOW_NOTES
    assert action.label == "Pull up this thread"
    assert action.payload["query"] == "follow up"


def test_plain_reply_suggests_nothing():
    sig = analyse("The report is ready")
    assert suggest_action(sig, infer_understanding(sig, None)).kind is ActionKind.NONE


# --------------------------------------------------------------------------- #
# next_occurrence
# --------------------------------------------------------------------------- #


_NOW = datetime(2026, 12, 10, 9, 0, tzinfo=timezone.utc)  # a Thursday


def test_next_occurrence_never_returns_the_same_weekday():
    assert next_occurrence("Thursday", "3pm", _NOW) == datetime(
        2026, 12, 17, 15, 0, tzinfo=timezone.utc
    )


def test_next_occurrence_tomorrow_keeps_the_time():
    assert next_occurrence("Tomorrow", "10:30", _NOW) == datetime(
        2026, 12, 11, 10, 30, tzinfo=timezone.utc
    )


def test_next_occurrence_unknown_day_falls_back_to_tomorrow_at_ten():
    assert next_occurrence("nonsense", None, _NOW) == datetime(
        2026, 12, 11, 10, 0, tzinfo=timezone.utc
    )
