"""Per-user memory.

Two backends behind one interface:

* ``Mem0Memory``  - hosted Mem0, used when MEM0_API_KEY is set. This is what
  gives "personalised intelligence": who the user is, how they write to their
  boss vs their partner, what they promised last week.
* ``LocalMemory`` - SQLite + token scoring. No key, no network, and it still
  performs the job of keeping the user's voice and facts consistent.

The agent never writes to memory directly; it proposes facts and we filter them
so trivial/duplicate entries don't pollute retrieval.
"""

from __future__ import annotations

import json
import re
import sqlite3
import time
from pathlib import Path

from app.models import MemoryHit


class MemoryBackend:
    name = "local"

    async def search(self, user_id: str, query: str, limit: int = 5) -> list[MemoryHit]: ...

    async def add(self, user_id: str, text: str, metadata: dict | None = None) -> None: ...

    async def all(self, user_id: str, limit: int = 50) -> list[MemoryHit]: ...


_TOKEN_RE = re.compile(r"[a-z0-9']+")


def _tokens(text: str) -> set[str]:
    return {t for t in _TOKEN_RE.findall(text.lower()) if len(t) > 2}


class LocalMemory(MemoryBackend):
    """Small, dependency-free store. Good enough for a single user's facts."""

    name = "local"

    def __init__(self, path: Path):
        path.parent.mkdir(parents=True, exist_ok=True)
        self._db = sqlite3.connect(path, check_same_thread=False)
        self._db.execute(
            """
            CREATE TABLE IF NOT EXISTS facts (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id TEXT NOT NULL,
                text TEXT NOT NULL,
                metadata TEXT NOT NULL DEFAULT '{}',
                created_at REAL NOT NULL
            )
            """
        )
        self._db.execute("CREATE INDEX IF NOT EXISTS idx_facts_user ON facts(user_id)")
        self._db.commit()

    async def add(self, user_id: str, text: str, metadata: dict | None = None) -> None:
        text = text.strip()
        if len(text) < 4:
            return
        cur = self._db.execute(
            "SELECT id FROM facts WHERE user_id = ? AND lower(text) = lower(?)", (user_id, text)
        )
        if cur.fetchone():
            return
        self._db.execute(
            "INSERT INTO facts (user_id, text, metadata, created_at) VALUES (?, ?, ?, ?)",
            (user_id, text, json.dumps(metadata or {}), time.time()),
        )
        self._db.commit()

    async def search(self, user_id: str, query: str, limit: int = 5) -> list[MemoryHit]:
        q = _tokens(query)
        rows = self._db.execute(
            "SELECT text, created_at FROM facts WHERE user_id = ? ORDER BY created_at DESC LIMIT 300",
            (user_id,),
        ).fetchall()
        scored: list[MemoryHit] = []
        now = time.time()
        for text, created in rows:
            overlap = len(q & _tokens(text))
            if not overlap and q:
                continue
            recency = max(0.0, 1.0 - (now - created) / (60 * 60 * 24 * 45))
            score = overlap / (len(q) or 1) * 0.8 + recency * 0.2
            scored.append(MemoryHit(text=text, score=round(score, 3), source="local"))
        scored.sort(key=lambda h: h.score, reverse=True)
        return scored[:limit]

    async def all(self, user_id: str, limit: int = 50) -> list[MemoryHit]:
        rows = self._db.execute(
            "SELECT text, created_at FROM facts WHERE user_id = ? ORDER BY created_at DESC LIMIT ?",
            (user_id, limit),
        ).fetchall()
        return [MemoryHit(text=t, score=1.0, source="local") for t, _ in rows]


class Mem0Memory(MemoryBackend):
    name = "mem0"

    def __init__(self, api_key: str):
        from mem0 import MemoryClient  # imported lazily: optional dependency

        self._client = MemoryClient(api_key=api_key)

    async def add(self, user_id: str, text: str, metadata: dict | None = None) -> None:
        if len(text.strip()) < 4:
            return
        self._client.add(
            messages=[{"role": "user", "content": text}], user_id=user_id, metadata=metadata or {}
        )

    async def search(self, user_id: str, query: str, limit: int = 5) -> list[MemoryHit]:
        res = self._client.search(query=query, user_id=user_id, limit=limit)
        items = res.get("results", res) if isinstance(res, dict) else res
        hits = []
        for item in items or []:
            if isinstance(item, dict):
                hits.append(
                    MemoryHit(
                        text=item.get("memory") or item.get("text", ""),
                        score=float(item.get("score") or 0.0),
                        source="mem0",
                    )
                )
        return hits[:limit]

    async def all(self, user_id: str, limit: int = 50) -> list[MemoryHit]:
        res = self._client.get_all(user_id=user_id, page_size=limit)
        items = res.get("results", res) if isinstance(res, dict) else res
        return [
            MemoryHit(text=i.get("memory", ""), score=1.0, source="mem0")
            for i in (items or [])
            if isinstance(i, dict)
        ]


# Facts worth remembering. Everything else is conversation noise.
_KEEP = re.compile(
    r"\b(my name is|i am|i'm|i work|i live|i prefer|i like|i hate|i don't like|"
    r"call me|my boss|my team|my wife|my husband|my partner|my manager|"
    r"i use|i always|i never|deadline|due|anniversary|birthday)\b",
    re.I,
)


def should_remember(text: str) -> bool:
    return bool(_KEEP.search(text)) and len(text) < 400


def build_memory_context(hits: list[MemoryHit], limit: int = 6) -> str:
    if not hits:
        return ""
    lines = [f"- {h.text}" for h in hits[:limit]]
    return "Known facts about this user (use for voice and context, never quote verbatim):\n" + "\n".join(
        lines
    )
