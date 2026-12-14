"""Monthly model-call cap and the one log line each model route writes.

Every request that reaches Claude Haiku counts once against the user's cap
(``CUE_MONTHLY_MODEL_CAP``, default 2000, per calendar month in UTC). The count
is taken before the model is called, so a user past the cap costs nothing more.

Counting is a single atomic statement in Postgres when ``DATABASE_URL`` is set.
Without a database the count lives in process memory: correct for one local
server, weak on serverless where instances do not share memory. The server says
so once in the log.

Logs carry the route, a request id, a hashed user id, token counts and the
outcome. They never carry screen text, instructions or replies.
"""

from __future__ import annotations

import asyncio
import hashlib
import logging
import threading
from contextvars import ContextVar
from dataclasses import dataclass
from datetime import UTC, datetime

from app.config import get_settings

route_log = logging.getLogger("cue.route")
log = logging.getLogger(__name__)


CAP_DETAIL = (
    "Monthly AI limit reached for this account. Quick replies on the phone still work; "
    "AI replies return next month."
)


class QuotaExceeded(Exception):
    """The user has used this month's model calls."""

    def __init__(self, used: int, cap: int):
        super().__init__(f"monthly model cap reached ({used}/{cap})")
        self.used = used
        self.cap = cap


@dataclass
class Usage:
    """Token counts summed over the model calls made inside one request."""

    input_tokens: int = 0
    output_tokens: int = 0


_usage: ContextVar[Usage | None] = ContextVar("cue_usage", default=None)


def begin_usage() -> Usage:
    """Start counting tokens for the current request."""
    current = Usage()
    _usage.set(current)
    return current


def record_usage(run_usage) -> None:
    """Add one model call's tokens to the current request. Never raises."""
    current = _usage.get()
    if current is None or run_usage is None:
        return
    current.input_tokens += int(getattr(run_usage, "input_tokens", 0) or 0)
    current.output_tokens += int(getattr(run_usage, "output_tokens", 0) or 0)


def user_ref(user_id: str) -> str:
    """A stable, non-reversible tag for logs. The raw id never leaves the server."""
    return "h:" + hashlib.sha256(user_id.encode()).hexdigest()[:12]


def _month() -> str:
    return datetime.now(UTC).strftime("%Y-%m")


_lock = threading.Lock()
_memory_counts: dict[tuple[str, str], int] = {}
_table_ready = False
_warned_no_db = False


def _warn_no_db_once() -> None:
    global _warned_no_db
    if not _warned_no_db:
        _warned_no_db = True
        log.warning("DATABASE_URL unset: model cap counts in process memory only (not shared across instances)")


def _reserve_db(url: str, user_id: str, month: str, cap: int) -> int | None:
    """Atomically add one call. Returns the new count, or None when at the cap."""
    import psycopg

    global _table_ready
    with psycopg.connect(url, connect_timeout=8) as db:
        if not _table_ready:
            db.execute(
                """
                CREATE TABLE IF NOT EXISTS cue_model_usage (
                    user_id text NOT NULL,
                    month text NOT NULL,
                    calls integer NOT NULL DEFAULT 0,
                    input_tokens bigint NOT NULL DEFAULT 0,
                    output_tokens bigint NOT NULL DEFAULT 0,
                    PRIMARY KEY (user_id, month)
                )
                """
            )
            _table_ready = True
        row = db.execute(
            """
            INSERT INTO cue_model_usage (user_id, month, calls)
            VALUES (%s, %s, 1)
            ON CONFLICT (user_id, month)
            DO UPDATE SET calls = cue_model_usage.calls + 1
            WHERE cue_model_usage.calls < %s
            RETURNING calls
            """,
            (user_id, month, cap),
        ).fetchone()
        return row[0] if row else None


def _add_tokens_db(url: str, user_id: str, month: str, usage: Usage) -> None:
    import psycopg

    with psycopg.connect(url, connect_timeout=8) as db:
        db.execute(
            """
            UPDATE cue_model_usage
            SET input_tokens = input_tokens + %s, output_tokens = output_tokens + %s
            WHERE user_id = %s AND month = %s
            """,
            (usage.input_tokens, usage.output_tokens, user_id, month),
        )


async def reserve(user_id: str) -> int:
    """Count one model call for this user this month. Raises QuotaExceeded at the cap.

    Returns the calls used so far, including this one.
    """
    settings = get_settings()
    cap = settings.cue_monthly_model_cap
    month = _month()
    if cap <= 0:
        raise QuotaExceeded(0, cap)
    if settings.database_url:
        try:
            used = await asyncio.to_thread(_reserve_db, settings.database_url, user_id, month, cap)
            if used is None:
                raise QuotaExceeded(cap, cap)
            return used
        except QuotaExceeded:
            raise
        except Exception as exc:  # noqa: BLE001 - a dead database must not stop drafting
            log.warning("quota store unreachable (%s); counting in process memory", type(exc).__name__)
    _warn_no_db_once()
    with _lock:
        key = (user_id, month)
        used = _memory_counts.get(key, 0)
        if used >= cap:
            raise QuotaExceeded(used, cap)
        _memory_counts[key] = used + 1
        return used + 1


async def record_tokens(user_id: str, usage: Usage) -> None:
    """Store a finished request's token counts. Never raises."""
    settings = get_settings()
    if not settings.database_url or (usage.input_tokens == 0 and usage.output_tokens == 0):
        return
    try:
        await asyncio.to_thread(_add_tokens_db, settings.database_url, user_id, _month(), usage)
    except Exception as exc:  # noqa: BLE001 - accounting must never cost a reply
        log.info("token accounting failed: %s", type(exc).__name__)


def log_route(
    *,
    route: str,
    request_id: str,
    user_id: str,
    model: str,
    used: int | None,
    cap: int,
    usage: Usage,
    started: float,
    outcome: str,
    **shape: object,
) -> None:
    """One line per model route: no content, only counts and outcome.

    ``shape`` describes the request (app, field, sizes, who spoke last) so a
    bad reply can be traced to what the phone sent. Never pass message text.
    """
    import time

    route_log.info(
        "route=%s req=%s user=%s model=%s used=%s/%d in=%d out=%d ms=%d outcome=%s%s",
        route,
        request_id,
        user_ref(user_id),
        model,
        used if used is not None else "-",
        cap,
        usage.input_tokens,
        usage.output_tokens,
        int((time.perf_counter() - started) * 1000),
        outcome,
        "".join(f" {k}={str(v).replace(' ', '_')}" for k, v in shape.items() if v not in (None, "")),
    )
