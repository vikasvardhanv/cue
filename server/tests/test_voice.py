"""Dictation cleanup: fillers out, case and punctuation restored, meaning intact."""

from __future__ import annotations

from app.models import Style
from app.services.voice import alternates, clean_transcript, shape


def test_clean_transcript_drops_fillers_and_capitalises():
    assert clean_transcript("um so i think we should uh go ahead") == (
        "So I think we should go ahead."
    )


def test_clean_transcript_keeps_spoken_contractions():
    assert clean_transcript("yeah i wanna do it") == "Yeah I wanna do it."


def test_clean_transcript_restores_sentence_boundaries():
    assert clean_transcript("hello there. how are you") == "Hello there. How are you."


def test_clean_transcript_drops_clause_fillers():
    assert clean_transcript("i mean, we can try") == "We can try."


def test_clean_transcript_collapses_spacing():
    assert clean_transcript("  spaced   out  ") == "Spaced out."


def test_clean_transcript_of_nothing_is_nothing():
    assert clean_transcript("") == ""


def test_shape_formal_expands_contractions_without_recapitalising():
    assert shape("i wanna go now.", Style.FORMAL) == "i want to go now."


def test_shape_casual_drops_the_terminal_full_stop():
    assert shape("i wanna go now.", Style.CASUAL) == "i wanna go now"


def test_shape_flirty_and_auto_leave_the_text_alone():
    assert shape("i wanna go now.", Style.FLIRTY) == "i wanna go now."
    assert shape("i wanna go now.", Style.AUTO) == "i wanna go now."


def test_alternates_offer_a_rewritten_first_sentence():
    assert alternates("um so i wanna go. it is fine.", Style.FORMAL) == [
        "um so i wanna go.",
        "um so i want to go. it is fine.",
    ]


def test_alternates_are_empty_when_nothing_changes():
    assert alternates("hello", Style.CASUAL) == []
