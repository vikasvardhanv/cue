"""Composition root.

Everything the routers need is built here, once, from settings. Three rules:

1. **Nothing here requires a key.** With an empty environment you get the
   heuristic reply engine, SQLite memory and stub integrations, and every
   endpoint still answers. This is what makes the demo honest and testable.
2. **Backends are chosen by config, not by import.** Callers ask
   ``get_memory()`` and get whichever backend is configured, so a router never
   branches on environment variables.
3. **Credentials are handed to the SDK, never read from the environment by it.**
   ``pydantic-settings`` fills ``Settings`` but does *not* populate
   ``os.environ``. Passing the bare ``"openai:gpt-4.1-mini"`` string to
   PydanticAI makes the provider look up ``OPENAI_API_KEY`` in the process
   environment, find nothing, and raise — which used to be swallowed into a
   silent ``heuristic-fallback``. Building the provider here with
   ``api_key=...`` from settings closes that gap.

Factories are cached because the local memory store holds an open SQLite
connection and the Composio client holds a session pool; rebuilding them per
request would leak both. Tests call ``reset_deps()`` to get a clean slate.
"""

from __future__ import annotations

import logging
from functools import lru_cache
from typing import Any

from app.config import Settings, get_settings
from app.services.integrations import ComposioIntegrations, Integrations, NoIntegrations, StubIntegrations
from app.services.memory import LocalMemory, Mem0Memory, MemoryBackend, PostgresMemory

log = logging.getLogger(__name__)

# mlx_lm.server's default bind. Used only when LLM_PROVIDER=local and no
# LLM_BASE_URL was given, so the zero-config local case still works.
_LOCAL_DEFAULT_BASE_URL = "http://localhost:8080/v1"


def _configured_model(provider: str, model_name: str) -> Any:
    """Build a provider-bound model, or fall back to a PydanticAI string ref.

    OpenAI and the OpenAI-compatible ``local`` path are constructed with an
    explicit ``OpenAIProvider`` so the key (or a placeholder for keyless local
    servers) and base URL travel with the model instead of being looked up in
    ``os.environ``. Other providers are attempted the same way and degrade to a
    string ref when their SDK extra is not installed.
    """
    settings = get_settings()

    if provider in ("openai", "local"):
        from pydantic_ai.models.openai import OpenAIChatModel
        from pydantic_ai.providers.openai import OpenAIProvider

        base_url = settings.llm_base_url or (_LOCAL_DEFAULT_BASE_URL if provider == "local" else None)
        # Local servers (MLX, llama.cpp, Ollama, LM Studio) ignore the key but
        # most clients refuse to send a request without one. A placeholder is
        # safe because it never leaves the LAN.
        api_key = settings.openai_api_key or ("local-no-key" if provider == "local" else None)
        return OpenAIChatModel(
            model_name,
            provider=OpenAIProvider(base_url=base_url, api_key=api_key),
        )

    try:
        if provider == "anthropic":
            from pydantic_ai.models.anthropic import AnthropicModel
            from pydantic_ai.providers.anthropic import AnthropicProvider

            return AnthropicModel(
                model_name, provider=AnthropicProvider(api_key=settings.anthropic_api_key)
            )
        if provider == "google":
            from pydantic_ai.models.google import GoogleModel
            from pydantic_ai.providers.google import GoogleProvider

            return GoogleModel(model_name, provider=GoogleProvider(api_key=settings.google_api_key))
    except Exception as exc:  # noqa: BLE001 - a missing extra must not stop boot
        log.warning(
            "%s provider extra is unavailable (%s); using the bare model ref. "
            "Install the extra or set the key in the process environment.",
            provider,
            exc,
        )

    # Last resort: the string form still works when the provider SDK can read
    # its key from the environment (e.g. a container that exports it).
    return f"{provider}:{model_name}"


@lru_cache
def get_memory() -> MemoryBackend:
    """Hosted Mem0 when a key exists, otherwise the local SQLite store."""
    settings = get_settings()
    if settings.database_url:
        try:
            return PostgresMemory(settings.database_url)
        except Exception as exc:  # noqa: BLE001 - a dead database must not stop typing
            logging.getLogger(__name__).warning("postgres memory unavailable: %s", type(exc).__name__)
    if settings.mem0_api_key:
        try:
            return Mem0Memory(settings.mem0_api_key)
        except Exception:  # noqa: BLE001 - a bad key must not stop the server booting
            pass
    return LocalMemory(settings.ensure_data_dir() / "memory.sqlite3")


@lru_cache
def get_integrations() -> Integrations:
    """Composio when a key exists, otherwise fixtures with the same shape."""
    settings = get_settings()
    # A pasted "COMPOSIO_API_KEY=ak_..." line is accepted as the key alone.
    key = (settings.composio_api_key or "").split("=", 1)[-1].strip().strip("\"'")
    if key:
        try:
            return ComposioIntegrations(key, settings.composio_user_id_prefix)
        except Exception as exc:  # noqa: BLE001
            log.warning("composio init failed: %s: %s", type(exc).__name__, str(exc)[:200])
            failed = f"Composio did not start ({type(exc).__name__}: {str(exc)[:160]})."
            if not settings.cue_demo_data:
                none = NoIntegrations()
                none.reason = failed
                return none
    return StubIntegrations() if settings.cue_demo_data else NoIntegrations()


@lru_cache
def get_model() -> Any | None:
    """The configured drafting model, or None when no provider is usable.

    Returned as a ready PydanticAI model object with its credential attached, so
    the SDK never has to guess where the key lives.
    """
    settings = get_settings()
    if not settings.llm_enabled:
        return None
    return _configured_model(settings.llm_provider, settings.llm_model)


@lru_cache
def get_vision_model() -> Any | None:
    """The multimodal model used for screenshot transcription.

    ``VISION_MODEL`` empty means "reuse the drafting model", so a single-provider
    setup needs one model name, not two.
    """
    settings = get_settings()
    if not settings.llm_enabled:
        return None
    return _configured_model(settings.llm_provider, settings.vision_model_name)


def vision_enabled() -> bool:
    """Whether a server-side model could read an image on this deployment."""
    return get_vision_model() is not None


def llm_model_ref() -> str | None:
    """Human-readable model identifier for logs and health. Never a credential."""
    settings = get_settings()
    if not settings.llm_enabled:
        return None
    return f"{settings.llm_provider}:{settings.llm_model}"


def engine_name() -> str:
    """Reported in responses and /health so the client knows what answered."""
    return "llm" if get_model() is not None else "heuristic"


def describe(settings: Settings | None = None) -> dict[str, str]:
    """Small, safe summary for /health. Never includes key material."""
    settings = settings or get_settings()
    return {
        "engine": engine_name(),
        "integrations": get_integrations().name,
        "memory": get_memory().name,
        "version": _version(),
    }


def _version() -> str:
    from app import __version__

    return __version__


def reset_deps() -> None:
    """Drop cached singletons. For tests and for re-reading changed settings."""
    get_memory.cache_clear()
    get_integrations.cache_clear()
    get_model.cache_clear()
    get_vision_model.cache_clear()
    get_settings.cache_clear()
