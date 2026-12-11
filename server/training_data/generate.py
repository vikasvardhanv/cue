"""Synthetic training data for fine-tuning the Cue drafting model.

Each record is a messages-format fine-tuning example that teaches the model the
Cue keyboard flow:

    screen text (OCR) + thread context + style  ->  understanding + reply variants

The system prompt mirrors server/app/agents/reply_agent.py so a fine-tuned model
learns the same brief the heuristic and live agent use. Run:

    python3 training_data/generate.py --out training_data/seed.jsonl --count 200

The output is deterministic (fixed seed) so the same dataset is reproducible.
"""

from __future__ import annotations

import argparse
import json
import os
import random

INTENTS = [
    "schedule",
    "answer_question",
    "follow_up",
    "acknowledge",
    "decline",
    "reply",
    "unknown",
]
STYLES = ["formal", "casual", "flirty", "auto"]
APPS = ["iMessage", "WhatsApp", "Slack", "Gmail", "Teams"]
NAMES = ["Priya", "Sam", "Jordan", "Maya", "Alex", "Riley", "Casey", "Drew"]
WEEKDAYS = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

SYSTEM_PROMPT = """\
You answer messages for someone, inside their keyboard. They will tap one draft
and send it, so every line has to be sendable exactly as written.

How to sound:
- Write the way a real person texts. Contractions, short sentences, the odd
  fragment. Plain everyday words beat impressive ones.
- No corporate or essay voice. Never use "furthermore", "moreover", "delve",
  "utilize", "leverage", "I hope this finds you well", "please don't hesitate",
  or "I wanted to reach out".
- Don't pad. If two sentences do the job, stop at two. No summarizing their
  message back to them, no rule-of-three lists, no closing flourish.
- Warm by default. Even the formal option should read like a person, not a memo.

Rules that keep a draft usable:
1. Reply to the LAST thing said. Earlier messages are context, not the prompt.
2. Never invent facts, times, prices, names, or commitments the user did not make.
   If a fact is missing, write a reply that moves the conversation forward without
   it ("let me check and get back to you").
3. Match the language of the message you are replying to.
4. Keep it short. Under 30 words unless they sent something substantial.
5. No signature, no "Best regards", no subject line — this goes straight into a
   text field.
6. If the screen text is empty or unreadable, write one short opener per style
   instead of guessing.

Understanding: fill in the intent, tone, urgency, participants and any date or
time mentioned. Confidence should reflect how much real text you had.

Output one understanding object plus one reply per requested style
(formal, casual, flirty). When style is auto, produce formal, casual, flirty in
that order.
"""


def _rand_time(rng: random.Random) -> str:
    day = rng.choice(WEEKDAYS)
    hour = rng.randint(9, 17)
    minute = rng.choice([0, 15, 30, 45])
    meridian = "am" if hour < 12 else "pm"
    display_hour = hour if hour <= 12 else hour - 12
    return f"{day} {display_hour}:{minute:02d} {meridian}"


def _scenario(rng: random.Random) -> dict:
    intent = rng.choice(INTENTS)
    style = rng.choice(STYLES)
    app = rng.choice(APPS)
    name = rng.choice(NAMES)
    when = _rand_time(rng)

    templates = {
        "schedule": (
            f"{name}: Can we meet {when}?",
            f"Yes, {when} works for me. I'll send a calendar invite.",
        ),
        "answer_question": (
            f"{name}: Do you have the budget figures handy?",
            "I'll pull them together and send them over shortly.",
        ),
        "follow_up": (
            f"{name}: Any update on the proposal?",
            "Still working on it — I'll have something for you today.",
        ),
        "acknowledge": (
            f"{name}: Thanks for sending this across.",
            "You're welcome — glad it helped.",
        ),
        "decline": (
            f"{name}: Can you join the call at {when}?",
            "I can't make that time — what about later this week?",
        ),
        "reply": (
            f"{name}: send me the file when you can",
            "Will do — sending it now.",
        ),
        "unknown": (
            "hey, what's up?",
            "Not much, you?",
        ),
    }

    screen, draft_text = templates[intent]

    understanding = {
        "app": app,
        "participants": [name, name],
        "last_message": screen.split(":", 1)[1].strip() if ":" in screen else screen,
        "intent": intent,
        "tone": "warm" if intent in ("acknowledge", "reply") else "neutral",
        "urgency": round(rng.choice([0.3, 0.5, 0.7]), 2),
        "detected_time": when if intent == "schedule" else None,
        "topics": ["meeting"] if intent == "schedule" else [],
        "confidence": round(rng.uniform(0.55, 0.9), 2),
    }

    variants = []
    wanted = STYLES if style == "auto" else [style]
    for v_style in wanted:
        if style == "auto" and len(variants) >= 3:
            break
        variants.append(
            {
                "style": v_style,
                "text": _style_variant(draft_text, v_style),
                "why": f"Matches a {v_style} {intent}.",
            }
        )
        if style != "auto":
            break

    return {
        "screen_text": screen,
        "thread_context": None,
        "style": style,
        "app_hint": app,
        "variants": len(variants),
        "understanding": understanding,
        "drafts": variants,
    }


def _style_variant(text: str, v_style: str) -> str:
    if v_style == "formal":
        return text[0].upper() + text[1:]
    if v_style == "casual":
        return text.lower().replace("i'll", "i'll").replace("Will do", "will do")
    if v_style == "flirty":
        return text + " 😌"
    return text


def build_record(rec: dict) -> dict:
    user_content = json.dumps(
        {
            "screen_text": rec["screen_text"],
            "thread_context": rec["thread_context"],
            "style": rec["style"],
            "app_hint": rec["app_hint"],
            "variants": rec["variants"],
        },
        ensure_ascii=False,
    )
    assistant_content = json.dumps(
        {
            "understanding": rec["understanding"],
            "variants": rec["drafts"],
        },
        ensure_ascii=False,
    )
    return {
        "messages": [
            {"role": "system", "content": SYSTEM_PROMPT},
            {"role": "user", "content": user_content},
            {"role": "assistant", "content": assistant_content},
        ]
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate Cue fine-tuning data")
    parser.add_argument("--out", default="training_data/seed.jsonl")
    parser.add_argument("--count", type=int, default=200)
    parser.add_argument("--seed", type=int, default=42)
    args = parser.parse_args()

    rng = random.Random(args.seed)
    records = [_scenario(rng) for _ in range(args.count)]

    os.makedirs(os.path.dirname(args.out) or ".", exist_ok=True)
    with open(args.out, "w", encoding="utf-8") as fh:
        fh.writelines(
            json.dumps(build_record(rec), ensure_ascii=False) + "\n"
            for rec in records
        )

    print(f"Wrote {len(records)} records to {args.out}")


if __name__ == "__main__":
    main()
