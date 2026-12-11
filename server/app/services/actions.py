"""The single place where anything outside Cue actually happens.

Mika's architecture document calls this the execution chokepoint, and it is the
right shape for a keyboard too. When an assistant can reach Gmail, Calendar and
Slack, the dangerous part is not reading — it is the one call that sends the
email. Routing every provider call through one function buys three things:

1. **One classification table.** Whether an action is reversible is decided in
   one place by tool slug, not guessed at each call site.
2. **A hard confirmation gate.** Irreversible actions are refused unless the
   client explicitly confirms, and the refusal is a normal response rather than
   a 500, so the app can show a sheet and retry with ``confirm: true``.
3. **One audit line.** We log the slug and outcome, never the arguments, because
   arguments are where recipient addresses and message bodies live.

Deliberately *not* here: a model deciding whether to send. The model may propose
an action; a person confirms it.
"""

from __future__ import annotations

import logging
import re
from dataclasses import dataclass

from app.models import ToolExecuteResponse
from app.services.integrations import Integrations

log = logging.getLogger(__name__)

# Slugs containing these verbs change the world for somebody else. Sending an
# email, posting a message, creating an event someone will be invited to,
# deleting or overwriting data — none of these can be undone by the user.
_IRREVERSIBLE = re.compile(
    r"(SEND|POST_MESSAGE|REPLY|CREATE_EVENT|CREATE_|DELETE|REMOVE|ARCHIVE|"
    r"UPDATE|PATCH|TRANSFER|PAY|INVITE|SHARE|PUBLISH|MOVE_)",
    re.I,
)

# Reading is always safe. This list lets us say so explicitly rather than
# relying on the regex above to miss them.
_READ_ONLY = re.compile(r"^(GET_|LIST_|SEARCH_|FETCH_|FIND_|READ_|RETRIEVE_)", re.I)


def is_irreversible(slug: str) -> bool:
    if _READ_ONLY.match(slug):
        return False
    return bool(_IRREVERSIBLE.search(slug))


@dataclass
class Decision:
    allowed: bool
    requires_confirmation: bool = False
    reason: str = ""


def classify(slug: str, confirm: bool) -> Decision:
    """Can this run now, must it wait for the user, or is it refused?"""
    if not slug.strip():
        return Decision(allowed=False, reason="empty tool slug")
    if is_irreversible(slug):
        if not confirm:
            return Decision(
                allowed=False,
                requires_confirmation=True,
                reason=f"{slug} is irreversible and needs explicit confirmation",
            )
        return Decision(allowed=True)
    return Decision(allowed=True)


async def execute(
    integrations: Integrations,
    *,
    user_id: str,
    slug: str,
    arguments: dict,
    confirm: bool,
) -> ToolExecuteResponse:
    decision = classify(slug, confirm)
    if not decision.allowed:
        log.info("tool refused slug=%s reason=%s", slug, decision.reason)
        return ToolExecuteResponse(
            ok=False,
            error=decision.reason,
            requires_confirmation=decision.requires_confirmation,
        )

    try:
        result = await integrations.execute(user_id, slug, arguments)
    except Exception as exc:  # noqa: BLE001 - provider errors are data, not crashes
        log.warning("tool failed slug=%s error=%s", slug, type(exc).__name__)
        return ToolExecuteResponse(ok=False, error=f"{type(exc).__name__}: {exc}")

    log.info("tool ran slug=%s ok=true", slug)
    return ToolExecuteResponse(ok=True, result=result or {})
