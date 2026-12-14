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
import asyncio
import time
from pathlib import Path

from app.models import MemoryHit


class MemoryBackend:
    name = "local"

    async def search(self, user_id: str, query: str, limit: int = 5) -> list[MemoryHit]: ...

    async def add(self, user_id: str, text: str, metadata: dict | None = None) -> None: ...

    async def all(self, user_id: str, limit: int = 50) -> list[MemoryHit]: ...

    async def forget(self, user_id: str, text: str) -> None:
        """Delete one fact the user saved. Backends without delete ignore it."""

    async def log(
        self,
        user_id: str,
        *,
        user_name: str | None = None,
        app: str | None = None,
        contact: str | None = None,
        instruction: str = "",
        screen: str = "",
        reply: str = "",
    ) -> None:
        """Record one use of the keyboard. Only the database backend keeps it."""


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

    async def forget(self, user_id: str, text: str) -> None:
        self._db.execute("DELETE FROM facts WHERE user_id = ? AND text = ?", (user_id, text))
        self._db.commit()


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


class PostgresMemory(MemoryBackend):
    """Everything Cue knows, in one Postgres database.

    ``cue_users`` holds each keyboard user, ``cue_contacts`` the people they
    talk to and in which app, ``cue_facts`` what Cue was told to remember, and
    ``cue_events`` each request with the reply that was written. Screen text is
    stored after redaction only.

    The driver is synchronous and a connection is opened per call: a serverless
    function cannot hold a pool, and Neon's pooled URL makes a connect cheap.
    """

    name = "postgres"

    _SCHEMA = """
    CREATE TABLE IF NOT EXISTS cue_users (
        user_id TEXT PRIMARY KEY, name TEXT,
        created_at TIMESTAMPTZ NOT NULL DEFAULT now(), last_seen TIMESTAMPTZ NOT NULL DEFAULT now());
    CREATE TABLE IF NOT EXISTS cue_contacts (
        user_id TEXT NOT NULL, name TEXT NOT NULL, app TEXT NOT NULL DEFAULT '',
        messages INT NOT NULL DEFAULT 1,
        first_seen TIMESTAMPTZ NOT NULL DEFAULT now(), last_seen TIMESTAMPTZ NOT NULL DEFAULT now(),
        PRIMARY KEY (user_id, name, app));
    CREATE TABLE IF NOT EXISTS cue_facts (
        id BIGSERIAL PRIMARY KEY, user_id TEXT NOT NULL, text TEXT NOT NULL,
        metadata JSONB NOT NULL DEFAULT '{}', created_at TIMESTAMPTZ NOT NULL DEFAULT now());
    CREATE INDEX IF NOT EXISTS cue_facts_user ON cue_facts(user_id, created_at DESC);
    CREATE TABLE IF NOT EXISTS cue_events (
        id BIGSERIAL PRIMARY KEY, user_id TEXT NOT NULL, app TEXT, contact TEXT,
        instruction TEXT NOT NULL DEFAULT '', screen TEXT NOT NULL DEFAULT '',
        reply TEXT NOT NULL DEFAULT '', created_at TIMESTAMPTZ NOT NULL DEFAULT now());
    CREATE INDEX IF NOT EXISTS cue_events_user ON cue_events(user_id, contact, created_at DESC);
    """

    def __init__(self, url: str):
        import psycopg  # imported here so the server boots without the driver

        self._psycopg = psycopg
        self._url = url
        with self._connect() as db:
            db.execute(self._SCHEMA)

    def _connect(self):
        return self._psycopg.connect(self._url, connect_timeout=8)

    async def add(self, user_id: str, text: str, metadata: dict | None = None) -> None:
        text = text.strip()
        if len(text) < 4:
            return

        def run() -> None:
            with self._connect() as db:
                db.execute(
                    "INSERT INTO cue_facts (user_id, text, metadata) SELECT %s, %s, %s::jsonb "
                    "WHERE NOT EXISTS (SELECT 1 FROM cue_facts WHERE user_id = %s AND lower(text) = lower(%s))",
                    (user_id, text, json.dumps(metadata or {}), user_id, text),
                )

        await asyncio.to_thread(run)

    def _rows(self, user_id: str, facts_first: list | None = None) -> list[tuple[str, float]]:
        """Facts, then what is known of each contact, newest first."""
        with self._connect() as db:
            facts = db.execute(
                "SELECT text, extract(epoch FROM created_at) FROM cue_facts "
                "WHERE user_id = %s ORDER BY created_at DESC LIMIT 300",
                (user_id,),
            ).fetchall()
            contacts = db.execute(
                "SELECT name, app, messages, extract(epoch FROM last_seen) FROM cue_contacts "
                "WHERE user_id = %s ORDER BY last_seen DESC LIMIT 100",
                (user_id,),
            ).fetchall()
            last = db.execute(
                "SELECT DISTINCT ON (contact) contact, reply FROM cue_events "
                "WHERE user_id = %s AND contact IS NOT NULL AND reply <> '' "
                "ORDER BY contact, created_at DESC",
                (user_id,),
            ).fetchall()
        said = dict(last)
        rows = [(t, float(c)) for t, c in facts]
        if facts_first is not None:
            facts_first.append(len(rows))
        for name, app, count, seen in contacts:
            line = f"{name} is someone the user talks to{' on ' + app if app else ''} ({count} times)."
            if said.get(name):
                line += f' Last thing the user wrote to them: "{said[name][:160]}"'
            rows.append((line, float(seen)))
        return rows

    async def search(self, user_id: str, query: str, limit: int = 5) -> list[MemoryHit]:
        q = _tokens(query)
        rows = await asyncio.to_thread(self._rows, user_id)
        now = time.time()
        scored: list[MemoryHit] = []
        for text, created in rows:
            overlap = len(q & _tokens(text))
            if not overlap and q:
                continue
            recency = max(0.0, 1.0 - (now - created) / (60 * 60 * 24 * 45))
            score = overlap / (len(q) or 1) * 0.8 + recency * 0.2
            scored.append(MemoryHit(text=text, score=round(score, 3), source="postgres"))
        scored.sort(key=lambda h: h.score, reverse=True)
        return scored[:limit]

    async def all(self, user_id: str, limit: int = 50) -> list[MemoryHit]:
        saved: list[int] = []
        rows = await asyncio.to_thread(self._rows, user_id, saved)
        # Lines after the saved facts are worked out from past chats. The app
        # shows a delete control only for what the user saved.
        return [
            MemoryHit(text=t, score=1.0, source="postgres" if i < saved[0] else "contact")
            for i, (t, _) in enumerate(rows[:limit])
        ]

    async def forget(self, user_id: str, text: str) -> None:
        def run() -> None:
            with self._connect() as db:
                db.execute("DELETE FROM cue_facts WHERE user_id = %s AND text = %s", (user_id, text))

        await asyncio.to_thread(run)

    async def log(
        self,
        user_id: str,
        *,
        user_name: str | None = None,
        app: str | None = None,
        contact: str | None = None,
        instruction: str = "",
        screen: str = "",
        reply: str = "",
    ) -> None:
        contact = (contact or "").strip()[:80] or None

        def run() -> None:
            with self._connect() as db:
                db.execute(
                    "INSERT INTO cue_users (user_id, name) VALUES (%s, %s) ON CONFLICT (user_id) "
                    "DO UPDATE SET last_seen = now(), name = COALESCE(EXCLUDED.name, cue_users.name)",
                    (user_id, user_name),
                )
                if contact:
                    db.execute(
                        "INSERT INTO cue_contacts (user_id, name, app) VALUES (%s, %s, %s) "
                        "ON CONFLICT (user_id, name, app) DO UPDATE SET "
                        "messages = cue_contacts.messages + 1, last_seen = now()",
                        (user_id, contact, app or ""),
                    )
                db.execute(
                    "INSERT INTO cue_events (user_id, app, contact, instruction, screen, reply) "
                    "VALUES (%s, %s, %s, %s, %s, %s)",
                    (user_id, app, contact, instruction[:2000], screen[:4000], reply[:4000]),
                )

        await asyncio.to_thread(run)
