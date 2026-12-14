"""Optional shared-secret auth.

A keyboard talks to this server over the network on the user's behalf, so a
deployment reachable from the internet should not be open. ``CUE_API_KEY``
turns on a single-header check; leaving it unset keeps the server open, which is
what a simulator demo wants.

This is not user auth. It is a door lock on the whole service, appropriate for a
personal deployment behind Tailscale or a LAN. A multi-tenant build would need
per-user tokens and per-user data isolation.
"""

from __future__ import annotations

from fastapi import Header, HTTPException, status

from app.config import get_settings


async def require_key(
    x_cadence_key: str | None = Header(default=None),
    x_cue_key: str | None = Header(default=None),
) -> None:
    """The iOS app sends ``X-Cadence-Key``; ``X-Cue-Key`` is kept for older builds."""
    expected = get_settings().cue_api_key
    if not expected:
        return
    supplied = x_cadence_key or x_cue_key
    if not supplied or not _constant_time_equal(supplied, expected):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="missing or invalid X-Cadence-Key",
        )


def _constant_time_equal(a: str, b: str) -> bool:
    import hmac

    return hmac.compare_digest(a.encode(), b.encode())
