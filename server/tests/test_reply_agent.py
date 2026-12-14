"""The drafting brief.

The agent is only as good as the brief it is handed, and the brief is the one
place where product policy (no signatures, no invented facts, formal first)
becomes prose. These tests pin the brief's shape so a refactor cannot quietly
change what the model is told.
"""

from __future__ import annotations

import pytest

from app.agents.reply_agent import (
    _BASE_INSTRUCTIONS,
    _STYLE_RULES,
    DraftContext,
    _instructions,
    build_agent,
    coerce_intent,
    order_variants,
)
from app.models import Intent, Style, Variant


def _v(style: Style, text: str, why: str = "") -> Variant:
    return Variant(style=style, text=text, why=why)


# --------------------------------------------------------------------------- #
# The brief
# --------------------------------------------------------------------------- #


def test_render_lays_out_every_fact_the_agent_may_use_in_order():
    ctx = DraftContext(
        screen_text="  Priya: Can we meet Thursday at 3pm?  ",
        style=Style.AUTO,
        app_hint="WhatsApp",
        thread_context="  earlier line  ",
        memory_context="They call you V.",
        upcoming_event="Design critique in 2h",
        locale="en-GB",
        me="Vikash",
        sender="Priya",
    )
    assert ctx.render() == (
        "App: WhatsApp\n\n"
        "The user is Vikash. The last message was sent by Priya. Reply to Priya as Vikash. "
        "Lines marked Me are the user's own.\n\n"
        "Phone locale (hint only, the message language wins): en-GB\n\n"
        "The user typed this in the reply field and has not sent it. It is the user's own words, not a message from anyone:\nearlier line\n\n"
        "Text on screen now:\nPriya: Can we meet Thursday at 3pm?\n\n"
        "Their calendar shows: Design critique in 2h\n\n"
        "They call you V.\n\n"
        "Write one reply in each of formal, casual and flirty. "
        "Put the most likely-to-be-sent reply first."
    )


def test_render_names_an_unknown_app_and_an_empty_screen():
    ctx = DraftContext(screen_text="", style=Style.FORMAL, variants=1)
    assert ctx.render() == (
        "App: unknown\n\n"
        "The user's name is not known. Who sent the last message is not shown. Work it out from the thread. Never write as the other person.\n\n"
        "Phone locale (hint only, the message language wins): en-US\n\n"
        "Text on screen now:\n(none)\n\n"
        "Write 1 alternative reply in the formal style. "
        "Put the most likely-to-be-sent reply first."
    )


def test_render_skips_optional_sections_that_are_empty():
    ctx = DraftContext(screen_text="hi", style=Style.CASUAL, thread_context="", memory_context="")
    rendered = ctx.render()
    assert "reply field" not in rendered
    assert "Their calendar shows" not in rendered
    assert rendered.count("\n\n") == 4


def test_who_is_talking_puts_the_reply_on_the_other_person():
    from app.agents.reply_agent import who_is_talking

    other = who_is_talking("Vikash", "Priya")
    assert "The user is Vikash." in other and "sent by Priya" in other
    assert "Reply to Priya as Vikash" in other

    own = who_is_talking("Vikash", "vikash")
    assert "sent by Vikash" in own and "Do not reply to themselves" in own

    # A model transcript marks the user's own bubbles "Me".
    assert "Do not reply to themselves" in who_is_talking("Vikash", "Me")
    assert "Do not reply to themselves" in who_is_talking(None, "me")

    unknown = who_is_talking(None, None)
    assert "name is not known" in unknown and "Never write as the other person" in unknown


def test_render_pluralises_the_request_count():
    one = DraftContext(screen_text="x", style=Style.CASUAL, variants=1).render()
    many = DraftContext(screen_text="x", style=Style.CASUAL, variants=4).render()
    assert "Write 1 alternative reply in the casual style." in one
    assert "Write 4 alternative replies in the casual style." in many


def test_render_truncates_screen_text_to_two_thousand_characters():
    rendered = DraftContext(screen_text="a" * 2500, style=Style.CASUAL).render()
    body = rendered.split("Text on screen now:\n", 1)[1].split("\n\nWrite", 1)[0]
    assert len(body) == 2000


def test_render_truncates_thread_context_to_two_thousand_characters():
    rendered = DraftContext(
        screen_text="x", style=Style.CASUAL, thread_context="b" * 2500
    ).render()
    body = rendered.split("not a message from anyone:\n", 1)[1].split("\n\nText on screen", 1)[0]
    assert len(body) == 2000


# --------------------------------------------------------------------------- #
# Instructions
# --------------------------------------------------------------------------- #


def test_style_rules_exist_for_the_three_real_styles_only():
    assert list(_STYLE_RULES) == [Style.FORMAL, Style.CASUAL, Style.FLIRTY]
    assert Style.AUTO not in _STYLE_RULES


def test_instructions_append_the_style_rubrics_to_the_base_brief():
    ins = _instructions(DraftContext(screen_text="x", style=Style.FORMAL))
    assert ins.startswith(_BASE_INSTRUCTIONS)
    assert "Style rubrics:" in ins
    # Exactly three rubrics. Count only the rubric section: the base brief has
    # its own bullets, which are none of this test's business.
    rubric_section = ins.split("Style rubrics:", 1)[1]
    assert rubric_section.count("\n- ") == 3
    assert "- Formal:" in ins
    assert "- Flirty:" in ins


def test_the_base_brief_forbids_signatures_and_invented_facts():
    # These two rules are the difference between a usable draft and a liability.
    assert "No signature" in _BASE_INSTRUCTIONS
    assert "Never invent facts" in _BASE_INSTRUCTIONS
    assert "Do not decide that the\n   user is the buyer or the seller" in _BASE_INSTRUCTIONS


def test_build_agent_defers_the_model_check():
    # Constructing the agent must not require credentials or a network.
    from pydantic_ai.models.test import TestModel

    assert build_agent(TestModel()) is not None


# --------------------------------------------------------------------------- #
# Ordering and dedupe
# --------------------------------------------------------------------------- #


def test_order_variants_puts_formal_then_casual_then_flirty():
    out = order_variants(
        [
            _v(Style.FLIRTY, "third"),
            _v(Style.CASUAL, "second"),
            _v(Style.FORMAL, "first"),
        ],
        Style.AUTO,
        5,
    )
    assert [(v.style, v.text) for v in out] == [
        (Style.FORMAL, "first"),
        (Style.CASUAL, "second"),
        (Style.FLIRTY, "third"),
    ]


def test_order_variants_keeps_input_order_within_one_style():
    out = order_variants(
        [_v(Style.FORMAL, "alpha"), _v(Style.FORMAL, "beta")], Style.AUTO, 5
    )
    assert [v.text for v in out] == ["alpha", "beta"]


def test_order_variants_dedupes_case_insensitively_and_keeps_the_first():
    out = order_variants(
        [_v(Style.FORMAL, "  Hello  "), _v(Style.CASUAL, "hello"), _v(Style.FORMAL, "HELLO!")],
        Style.AUTO,
        5,
    )
    # "hello" collapses into "Hello"; "HELLO!" is a different string and survives.
    assert [v.text for v in out] == ["Hello", "HELLO!"]


def test_order_variants_drops_blank_text():
    out = order_variants([_v(Style.FORMAL, "   "), _v(Style.CASUAL, "real")], Style.AUTO, 5)
    assert [v.text for v in out] == ["real"]


def test_order_variants_trims_text_and_why():
    out = order_variants([_v(Style.FORMAL, "  padded  ", "  because  ")], Style.AUTO, 5)
    assert out[0].text == "padded"
    assert out[0].why == "because"


def test_order_variants_caps_why_at_140_characters():
    out = order_variants([_v(Style.FORMAL, "x", "w" * 200)], Style.AUTO, 5)
    assert len(out[0].why) == 140


def test_order_variants_treats_auto_as_formal():
    out = order_variants([_v(Style.AUTO, "from auto")], Style.AUTO, 5)
    assert out[0].style is Style.FORMAL
    assert out[0].text == "from auto"


def test_order_variants_prefers_the_requested_style():
    out = order_variants(
        [_v(Style.FORMAL, "f"), _v(Style.CASUAL, "c"), _v(Style.FLIRTY, "fl")],
        Style.FLIRTY,
        5,
    )
    assert [v.text for v in out] == ["fl"]


def test_order_variants_falls_back_to_everything_when_the_style_is_absent():
    # Asking for casual when nothing is casual must not show an empty bar.
    out = order_variants(
        [_v(Style.FORMAL, "f"), _v(Style.FLIRTY, "fl")], Style.CASUAL, 5
    )
    assert [v.text for v in out] == ["f", "fl"]


def test_order_variants_applies_the_limit_after_style_filtering():
    many = [_v(Style.FORMAL, f"f{i}") for i in range(5)]
    assert [v.text for v in order_variants(many, Style.FORMAL, 2)] == ["f0", "f1"]


def test_order_variants_of_nothing_is_nothing():
    assert order_variants([], Style.AUTO, 3) == []


# --------------------------------------------------------------------------- #
# Intent coercion
# --------------------------------------------------------------------------- #


def test_coerce_intent_accepts_strings_and_enums():
    assert coerce_intent("schedule") is Intent.SCHEDULE
    assert coerce_intent(Intent.DECLINE) is Intent.DECLINE


@pytest.mark.parametrize("bogus", ["", "not-an-intent", "SCHEDULE", "reply "])
def test_coerce_intent_falls_back_to_reply(bogus):
    assert coerce_intent(bogus) is Intent.REPLY
