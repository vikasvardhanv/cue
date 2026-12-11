"""Dictation cleanup.

Speech-to-text gives you the words, not the writing. On-device recognition
(``SFSpeechRecognizer`` streamed from the keyboard's hidden web view) already
punctuates reasonably well, so this layer does the small, safe, deterministic
work rather than rewriting what the user said:

* remove hesitation noise ("um", "uh", "you know,") but never content words,
* restore sentence case and a terminal full stop,
* apply a light style pass that stays faithful to the speaker's meaning.

Rule of thumb: a dictation result must never say something the user did not
say. Nothing here paraphrases.
"""

from __future__ import annotations

import re

from app.models import Style

# Hesitation noise only. "like" is deliberately absent: it is a real word far
# more often than it is a filler, and deleting it changes meaning.
_FILLERS = re.compile(r"\b(?:um+|uh+|uhm+|erm+|hmm+|mm+|ah+)\b[,]?", re.I)
_CLAUSE_FILLER = re.compile(r"(?:^|(?<=[.!?]\s))(?:you know|i mean|sort of|kind of)\b[,]?\s*", re.I)
_SPACE_RE = re.compile(r"[ \t]{2,}")
_SENTENCE_SPLIT = re.compile(r"(?<=[.!?])\s+")

# Spoken forms that read badly in writing. Deliberately conservative.
_FORMALISE = {
    "gonna": "going to",
    "wanna": "want to",
    "gotta": "have to",
    "kinda": "kind of",
    "ya": "you",
    "yeah": "yes",
    "nope": "no",
    "cuz": "because",
    "coz": "because",
    "til": "until",
}


def _capitalise(sentence: str) -> str:
    for i, ch in enumerate(sentence):
        if ch.isalpha():
            return sentence[:i] + ch.upper() + sentence[i + 1 :]
    return sentence


def clean_transcript(text: str) -> str:
    """Remove hesitations and normalise spacing and sentence case."""
    out = text.strip()
    if not out:
        return ""
    out = _FILLERS.sub("", out)
    out = _CLAUSE_FILLER.sub("", out)
    out = _SPACE_RE.sub(" ", out)
    out = re.sub(r"\s+([,.!?])", r"\1", out)
    out = re.sub(r"([,.!?])(?=\S)", r"\1 ", out)

    sentences = [s.strip() for s in _SENTENCE_SPLIT.split(out) if s.strip()]
    sentences = [_capitalise(s) for s in sentences]
    out = " ".join(sentences).strip()
    out = re.sub(r"\bi\b", "I", out)
    if out and out[-1] not in ".!?":
        out += "."
    return _SPACE_RE.sub(" ", out).strip()


def _expand_formal(text: str) -> str:
    for casual, formal in _FORMALISE.items():
        text = re.sub(rf"\b{casual}\b", formal, text, flags=re.I)
    return text


def shape(text: str, style: Style) -> str:
    """Apply the requested voice without changing what was said."""
    if not text:
        return ""
    if style is Style.FORMAL:
        return _expand_formal(text)
    if style is Style.CASUAL:
        # People do not speak in full stops; drop a lone trailing period.
        return text[:-1] if text.endswith(".") and not text.endswith("..") else text
    if style is Style.FLIRTY:
        return text
    return text


def alternates(text: str, style: Style) -> list[str]:
    """Two useful variations: a tightened one and a formalised one.

    Offered as small chips under the dictation, not as replacements — the
    transcript the user spoke stays the default.
    """
    out: list[str] = []
    sentences = [s for s in _SENTENCE_SPLIT.split(text) if s.strip()]
    if len(sentences) > 1:
        out.append(" ".join(sentences[:1]))
    formal = shape(text, Style.FORMAL)
    if formal and formal != text:
        out.append(formal)
    return out[:2]
