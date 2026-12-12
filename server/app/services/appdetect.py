"""Work out which app the user is typing in.

iOS gives a keyboard extension no public way to read the host app's bundle id,
so the app is inferred from two things the keyboard does have:

* the OCR text of the captured screen, which carries each app's own chrome
  ("Reply all", "last seen", "Message #general");
* the traits of the focused text field (keyboard type, return key), sent by
  the keyboard as ``field_hint``.

An explicit ``app_hint`` from the client always wins. The result is a guess
with a confidence, never a fact: callers show it, they do not rely on it.
"""

from __future__ import annotations

import re
from dataclasses import dataclass

# (name, category, markers). A marker is a regex matched case-insensitively
# against the screen text. The app's own name counts double.
_APPS: list[tuple[str, str, list[str]]] = [
    ("Gmail", "email", [r"\breply all\b", r"\bto me\b", r"\bcompose\b", r"\bpromotions\b", r"\binbox\b", r"\bunsubscribe\b"]),
    ("Outlook", "email", [r"\bfocused\b.*\bother\b", r"\breply all\b", r"\bsent from outlook\b"]),
    ("Mail", "email", [r"\bmailboxes\b", r"\bcc/bcc\b", r"\bsent from my iphone\b", r"^subject:"]),
    ("WhatsApp", "chat", [r"\blast seen\b", r"\bend-to-end encrypted\b", r"\btap for contact info\b", r"\btyping\.\.\.", r"\bonline\b"]),
    ("Messages", "chat", [r"\bimessage\b", r"\btext message\b", r"\bdelivered\b", r"\bread \d{1,2}:\d{2}"]),
    ("Telegram", "chat", [r"\blast seen recently\b", r"\bsaved messages\b", r"\bsubscribers\b"]),
    ("Instagram", "social", [r"\bactive now\b", r"\bmessage\.\.\.", r"\breels?\b", r"\bseen just now\b", r"\bfollowed by\b"]),
    ("Slack", "work_chat", [r"message #[\w-]+", r"\bhuddle\b", r"\bthreads\b", r"\breply in thread\b", r"#[\w-]+\s+channel"]),
    ("Teams", "work_chat", [r"\bmicrosoft teams\b", r"\btype a (new )?message\b.*\bmeet\b", r"\bjoin\b.*\bmeeting\b"]),
    ("Discord", "work_chat", [r"\bmessage #[\w-]+", r"\bserver boost\b", r"\bdirect messages\b", r"\bnitro\b"]),
    ("LinkedIn", "professional", [r"\b(1st|2nd|3rd)\b", r"\bconnections?\b", r"\bwrite a message\b", r"\binmail\b", r"\bopen to work\b"]),
    ("X", "social", [r"\bpost your reply\b", r"\breposts?\b", r"\bfor you\b.*\bfollowing\b", r"\bwhat is happening\b"]),
    ("Tinder", "dating", [r"\byou matched\b", r"\bit's a match\b", r"\bsuper like\b"]),
    ("Hinge", "dating", [r"\bmost compatible\b", r"\bsend a rose\b", r"\byour turn\b"]),
    ("Bumble", "dating", [r"\bextend match\b", r"\bbeeline\b", r"\bmake the first move\b"]),
    ("Notes", "writing", [r"\bfolders\b.*\bnotes\b", r"\bquick note\b"]),
    ("Safari", "browser", [r"https?://", r"\bsearch or enter website\b", r"\bwww\.[\w-]+\.\w+"]),
]

# What a good reply looks like in each kind of app. Fed to the model as a rule
# and shown to the user as the reason behind the draft.
_RULES: dict[str, str] = {
    "email": "Email: greeting line, short paragraphs, a clear ask or answer, sign-off with the user's name. No emoji.",
    "chat": "Personal chat: one or two short lines, how people text. No greeting, no sign-off.",
    "work_chat": "Work chat: brief and direct, no greeting or sign-off. State the answer or the next step first.",
    "professional": "Professional network: courteous and specific, two to four sentences, no slang, no emoji.",
    "social": "Social: short, in the user's voice. Match the energy of the post or message.",
    "dating": "Dating: warm, specific to what they wrote, one question to keep it going. Never explicit.",
    "writing": "Writing: continue or improve the user's own text. Do not address anyone.",
    "browser": "Web form or search: give exactly the text the field needs, nothing conversational.",
    "unknown": "Unknown app: plain, neutral, sendable as written.",
}

# Field traits the keyboard can read from its text proxy.
_FIELD_CATEGORY = {"email": "email", "url": "browser", "search": "browser", "send": "chat"}


@dataclass(frozen=True)
class AppContext:
    name: str | None
    category: str
    confidence: float
    source: str  # "hint" | "screen" | "field" | "none"

    @property
    def rule(self) -> str:
        return _RULES[self.category]


def _category_of(name: str) -> str:
    lowered = name.strip().lower()
    for app, category, _ in _APPS:
        if app.lower() == lowered:
            return category
    return "unknown"


def detect_app(
    screen_text: str | None,
    app_hint: str | None = None,
    field_hint: str | None = None,
) -> AppContext:
    """Best guess at the host app. Explicit hint, then screen chrome, then field traits."""
    if app_hint and app_hint.strip():
        name = app_hint.strip()
        return AppContext(name=name, category=_category_of(name), confidence=1.0, source="hint")

    text = screen_text or ""
    best: tuple[int, str, str] | None = None
    for name, category, markers in _APPS:
        score = sum(1 for m in markers if re.search(m, text, re.I | re.M))
        if re.search(rf"\b{re.escape(name)}\b", text, re.I) and name not in ("X", "Mail", "Notes", "Messages"):
            score += 2
        if score and (best is None or score > best[0]):
            best = (score, name, category)

    field_category = _FIELD_CATEGORY.get((field_hint or "").strip().lower())

    if best is not None:
        score, name, category = best
        # One marker alone is weak ("online" appears everywhere). A matching
        # field trait is independent evidence and raises it.
        confidence = min(0.95, 0.2 + 0.2 * score)
        if field_category == category:
            confidence = min(0.95, confidence + 0.15)
        if confidence >= 0.5:
            return AppContext(name=name, category=category, confidence=round(confidence, 2), source="screen")

    if field_category:
        return AppContext(name=None, category=field_category, confidence=0.4, source="field")
    return AppContext(name=None, category="unknown", confidence=0.0, source="none")
