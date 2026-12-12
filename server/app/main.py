"""The Cue HTTP service.

Boot it with::

    ./.venv/bin/uvicorn app.main:app --reload --port 8000

Two things are deliberate here.

**Nothing blocks boot.** The composition root falls back to local memory and
fixtures when credentials are absent or broken, so ``import app.main`` never
needs a network call. A deployment with a model configured but unreachable
still serves, and ``/health`` says which engine answered.

**The door is optional.** ``CUE_API_KEY`` turns on a single shared-secret check
across every router (see ``app.security``). Unset means open, which is what the
simulator and a local demo want.
"""

from __future__ import annotations

import logging
from contextlib import asynccontextmanager

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import RedirectResponse

from app import __version__
from app.config import get_settings
from app.deps import describe, get_model, llm_model_ref
from app.routers import agent, draft, health, memory, proactive, tools, vision, voice

log = logging.getLogger("cue")


@asynccontextmanager
async def lifespan(app: FastAPI):
    """Prepare the data directory and report the shape of this deployment once."""
    settings = get_settings()
    logging.basicConfig(
        level=getattr(logging, settings.log_level.upper(), logging.INFO),
        format="%(levelname)s %(name)s: %(message)s",
    )
    settings.ensure_data_dir()

    # Resolve the backends at boot so a missing optional dependency shows up in
    # the log rather than in someone's message field. Both factories degrade
    # rather than raise, so this is a report, not a gate.
    info = describe(settings)
    log.info(
        "cue %s ready: engine=%s memory=%s integrations=%s auth=%s",
        __version__,
        info["engine"],
        info["memory"],
        info["integrations"],
        "on" if settings.cue_api_key else "off",
    )
    if not settings.llm_enabled:
        log.info("no model configured: /draft will answer with the heuristic engine")
    else:
        # Warm the model at boot so the first tap responds immediately instead of
        # paying the cold-start latency on the user's first message.
        try:
            _ = get_model()
            ref = llm_model_ref()
            log.info("model warmed: %s", ref if ref else "unknown")
        except Exception as exc:  # noqa: BLE001
            log.warning("model warm-up failed: %s", exc)

    yield


def create_app() -> FastAPI:
    settings = get_settings()

    app = FastAPI(
        title="Cue",
        version=__version__,
        summary="Reads the screen, drafts the reply, stays inside the keyboard.",
        description=(
            "Backend for the Cue iOS keyboard. Every endpoint answers without "
            "credentials; model, memory and integration backends are selected by "
            "configuration and degrade to local implementations."
        ),
        lifespan=lifespan,
    )

    app.add_middleware(
        CORSMiddleware,
        allow_origins=settings.cors_list or ["*"],
        # A wildcard origin cannot be paired with credentials, and a keyboard
        # sends a header rather than a cookie, so this stays False either way.
        allow_credentials=False,
        allow_methods=["*"],
        allow_headers=["*"],
    )

    for module in (health, draft, agent, vision, voice, proactive, memory, tools):
        app.include_router(module.router)

    @app.get("/", include_in_schema=False)
    async def root() -> RedirectResponse:
        """A bare root is almost always someone checking the server is up."""
        return RedirectResponse(url="/health")

    return app


app = create_app()


if __name__ == "__main__":  # pragma: no cover - convenience for `python -m app.main`
    import uvicorn

    uvicorn.run("app.main:app", host="127.0.0.1", port=8000, reload=True)
