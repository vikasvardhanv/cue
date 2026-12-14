"""Screenshot understanding.

The privacy contract lives here, so these tests are as much about what must
*not* happen (secrets reaching the drafting model, memory or the logs) as
about the parsed result.
"""

from __future__ import annotations

import base64

import pytest

from app.services.vision import (
    _media_type,
    _transcribe_with_model,
    read_screen,
    strip_ui_chrome,
)

PNG = b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR"
JPEG = b"\xff\xd8\xff\xe0\x00\x10JFIF"
GIF = b"GIF89a\x01\x00\x01\x00"


def test_strip_ui_chrome_drops_the_status_bar_and_nav_buttons():
    raw = "9:41\n100%\nWi-Fi\nCancel\nPriya: Can we meet Thursday at 3pm?\nSend\n\n done \n"
    assert strip_ui_chrome(raw) == "Priya: Can we meet Thursday at 3pm?"


@pytest.mark.parametrize(
    "line",
    ["9:41", "23:59", "100%", "82 %", "Wi-Fi", "wifi", "LTE", "5G", "4g", "Cancel", "Back", "Done", "Send", "Edit", "<"],
)
def test_each_chrome_line_is_dropped(line):
    assert strip_ui_chrome(f"{line}\nhello there") == "hello there"


@pytest.mark.parametrize("line", ["9:41pm", "Call me", "Send it over", "Back to work", "Email Sam"])
def test_real_text_survives_the_chrome_filter(line):
    assert strip_ui_chrome(line) == line


def test_strip_ui_chrome_keeps_blank_line_structure_out_of_the_result():
    assert strip_ui_chrome("\n\n  \nhey\n\n") == "hey"


def test_strip_ui_chrome_of_empty_input_is_empty():
    assert strip_ui_chrome("") == ""


def test_media_type_reads_png_and_jpeg_magic_bytes():
    assert _media_type(PNG) == "image/png"
    assert _media_type(JPEG) == "image/jpeg"


def test_media_type_falls_back_to_png():
    assert _media_type(GIF) == "image/png"
    assert _media_type(b"") == "image/png"


async def test_transcription_refuses_without_a_model():
    with pytest.raises(RuntimeError, match="no multimodal model configured"):
        await _transcribe_with_model(base64.b64encode(PNG).decode(), None)


async def test_device_ocr_is_preferred_and_never_calls_a_model():
    res = await read_screen(ocr_text="Priya: Can we meet Thursday at 3pm?", app_hint="WhatsApp")
    assert res.engine == "ocr"
    assert res.screen_text == "Priya: Can we meet Thursday at 3pm?"
    assert res.understanding.app == "WhatsApp"
    assert res.understanding.intent == "schedule"
    assert res.understanding.participants == ["Priya", "Priya"]
    assert res.redactions == []


async def test_ocr_is_used_for_an_image_when_no_model_is_configured():
    res = await read_screen(
        ocr_text="The report is ready",
        image_b64=base64.b64encode(PNG).decode(),
        app_hint="Mail",
    )
    assert res.engine == "ocr"
    assert res.screen_text == "The report is ready"


async def test_confidence_is_capped_because_a_screenshot_has_no_history():
    res = await read_screen(ocr_text="Priya: Can we meet Thursday at 3pm?")
    assert res.understanding.confidence == 0.55


async def test_empty_screen_stays_unknown_and_low_confidence():
    res = await read_screen()
    assert res.engine == "ocr"
    assert res.screen_text == ""
    assert res.understanding.intent == "unknown"
    assert res.understanding.confidence == 0.2
    assert res.understanding.last_message == ""


async def test_secrets_are_stripped_before_the_understanding_is_built():
    res = await read_screen(ocr_text="password: hunter2")
    assert res.screen_text == "[password]"
    assert res.redactions == ["[password]"]
    assert "hunter2" not in res.screen_text


async def test_a_card_number_and_an_otp_are_both_removed():
    res = await read_screen(ocr_text="card 4111111111111111\nyour code: 123456")
    assert res.screen_text == "card [card]\nyour [code]"
    assert res.redactions == ["[card]", "[code]"]


async def test_an_image_without_a_configured_model_degrades_to_none():
    res = await read_screen(
        image_b64=base64.b64encode(PNG).decode(), app_hint="Gmail", model=None
    )
    assert res.engine == "none"
    assert res.screen_text == ""
    assert res.understanding.app == "Gmail"
    assert res.understanding.confidence == 0.0
    assert res.understanding.intent == "reply"


async def test_undecodable_base64_is_a_clean_none_not_an_exception():
    from pydantic_ai.models.test import TestModel

    res = await read_screen(image_b64="not-base64!!", model=TestModel())
    assert res.engine == "none"
    assert res.screen_text == ""
    assert res.understanding.confidence == 0.0


async def test_ocr_chrome_is_stripped_before_analysis():
    res = await read_screen(ocr_text="9:41\n100%\nCancel\nHello Sam, how are you?\nSend")
    assert res.screen_text == "Hello Sam, how are you?"
    assert res.understanding.intent == "answer_question"
    assert res.understanding.tone == "warm"


async def test_a_model_transcript_beats_ocr_because_it_keeps_the_speakers():
    from pydantic_ai.models.test import TestModel

    res = await read_screen(
        image_b64=base64.b64encode(PNG).decode(),
        ocr_text="Did you book the tickets?\nReached home",
        model=TestModel(custom_output_text="Neha: Reached home\nMe: Did you book the tickets?"),
    )
    assert res.engine == "vision"
    assert res.screen_text == "Neha: Reached home\nMe: Did you book the tickets?"


async def test_a_model_transcript_is_redacted_like_any_other_text():
    from pydantic_ai.models.test import TestModel

    res = await read_screen(
        image_b64=base64.b64encode(PNG).decode(),
        model=TestModel(custom_output_text="Bank: your code: 123456"),
    )
    assert res.engine == "vision"
    assert "123456" not in res.screen_text
    assert res.redactions == ["[code]"]


async def test_ocr_covers_a_failed_model_read():
    from pydantic_ai.models.test import TestModel

    res = await read_screen(image_b64="not-base64!!", ocr_text="Priya: hello there", model=TestModel())
    assert res.engine == "ocr"
    assert res.screen_text == "Priya: hello there"


def test_the_transcribe_prompt_asks_for_screen_context_and_skips_the_unsent_draft():
    from app.services.vision import TRANSCRIBE_PROMPT

    assert "square brackets" in TRANSCRIBE_PROMPT and "listing" in TRANSCRIBE_PROMPT
    assert "unsent draft" in TRANSCRIBE_PROMPT


def test_a_bracket_context_line_is_not_a_speaker():
    from app.services.heuristic import analyse

    sig = analyse("[Marketplace chat with Chris. Listing: Ladder, $90]\nChris: Others sell for $60 used.\nMe: Okay")
    assert sig.sender == "Me" and "Chris" in sig.participants
    assert all("Marketplace" not in p for p in sig.participants)
