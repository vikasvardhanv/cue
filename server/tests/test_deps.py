"""The composition root.

These tests pin the one bug that made a configured API key silently useless:
``pydantic-settings`` fills ``Settings`` from ``.env`` but never ``os.environ``,
while the provider SDK reads the key from the environment. If a key only lives
in ``.env``, the model must still be built with it attached — otherwise every
call fails and the reply engine quietly degrades to templates.
"""

from __future__ import annotations

import logging

import pytest

from app.config import Settings
from app.deps import _configured_model, get_model, get_vision_model, llm_model_ref


class _SettingsStub:
    """Callable stand-in for ``get_settings`` that also supports ``cache_clear``."""

    def __init__(self, settings: Settings):
        self._settings = settings

    def __call__(self) -> Settings:
        return self._settings

    def cache_clear(self) -> None:  # called by ``reset_deps``
        return None


@pytest.fixture
def use_settings(monkeypatch):
    """Make ``app.deps`` read settings built from a temp ``.env`` file."""

    def _apply(**env_values: str) -> Settings:
        lines = "\n".join(f"{key}={value}" for key, value in env_values.items())
        from pathlib import Path
        import tempfile

        path = Path(tempfile.mkdtemp()) / ".env"
        path.write_text(lines + "\n", encoding="utf-8")
        settings = Settings(_env_file=path)
        monkeypatch.setattr("app.deps.get_settings", _SettingsStub(settings))
        return settings

    return _apply


def test_dotenv_only_key_reaches_the_model(monkeypatch, use_settings):
    # The regression: the key is in .env, not the process environment.
    monkeypatch.delenv("OPENAI_API_KEY", raising=False)
    use_settings(LLM_PROVIDER="openai", LLM_MODEL="gpt-4.1-mini", OPENAI_API_KEY="sk-from-dotenv")

    model = get_model()

    assert model is not None
    assert model.model_name == "gpt-4.1-mini"
    assert model.provider.client.api_key == "sk-from-dotenv"


def test_local_provider_needs_no_cloud_key(monkeypatch, use_settings):
    monkeypatch.delenv("OPENAI_API_KEY", raising=False)
    use_settings(LLM_PROVIDER="local", LLM_MODEL="mlx-community/Llama-3.2-3B-Instruct-4bit")

    model = get_model()

    assert model is not None
    # mlx_lm.server's default bind, and a placeholder the server ignores.
    assert str(model.provider.client.base_url).rstrip("/") == "http://localhost:8080/v1"
    assert model.provider.client.api_key == "local-no-key"
    assert llm_model_ref() is not None


def test_llm_base_url_is_honored(use_settings):
    use_settings(
        LLM_PROVIDER="local",
        LLM_MODEL="qwen2.5-3b-instruct",
        LLM_BASE_URL="http://192.168.1.20:1234/v1",
    )

    model = get_model()

    assert str(model.provider.client.base_url).rstrip("/") == "http://192.168.1.20:1234/v1"


def test_vision_model_empty_reuses_the_drafting_model(use_settings):
    use_settings(LLM_PROVIDER="openai", LLM_MODEL="gpt-4.1-mini", OPENAI_API_KEY="sk-x")

    vision = get_vision_model()

    assert vision is not None
    assert vision.model_name == "gpt-4.1-mini"


def test_vision_model_override_is_used(use_settings):
    use_settings(
        LLM_PROVIDER="openai",
        LLM_MODEL="gpt-4.1-mini",
        VISION_MODEL="gpt-4.1",
        OPENAI_API_KEY="sk-x",
    )

    vision = get_vision_model()

    assert vision.model_name == "gpt-4.1"


def test_no_provider_means_no_model(use_settings):
    use_settings(LLM_PROVIDER="none")

    assert get_model() is None
    assert get_vision_model() is None
    assert llm_model_ref() is None


def test_openai_without_a_key_is_not_reported_as_ready(monkeypatch, use_settings):
    monkeypatch.delenv("OPENAI_API_KEY", raising=False)
    use_settings(LLM_PROVIDER="openai", LLM_MODEL="gpt-4.1-mini")

    assert get_model() is None


def test_the_openai_key_travels_on_the_provider_not_the_process_env(monkeypatch):
    # Construct the model directly from settings carrying a key while the
    # process environment stays empty, then prove the key is attached.
    monkeypatch.delenv("OPENAI_API_KEY", raising=False)
    settings = Settings(
        llm_provider="openai", llm_model="gpt-4.1-mini", openai_api_key="sk-direct"
    )
    monkeypatch.setattr("app.deps.get_settings", _SettingsStub(settings))

    model = _configured_model("openai", settings.llm_model)

    assert model.provider.client.api_key == "sk-direct"


@pytest.mark.asyncio
async def test_a_failing_model_surfaces_the_real_reason(caplog, use_settings):
    """A broken model call must name its failure and fall back honestly."""
    from pydantic_ai.models.function import FunctionModel

    from app.deps import get_integrations, get_memory
    from app.models import DraftRequest
    from app.services.drafting import draft

    use_settings(LLM_PROVIDER="none")  # the heuristic engine still answers

    async def explode(messages, info):
        raise RuntimeError("invalid api key: sk-…")

    req = DraftRequest(
        user_id="u1",
        screen_text="Hey, are we still on for dinner at 8?",
        app_hint="iMessage",
    )

    with caplog.at_level(logging.WARNING, logger="app.services.drafting"):
        res = await draft(
            req,
            memory=get_memory(),
            integrations=get_integrations(),
            model=FunctionModel(explode),
            suggest_proactive=False,
        )

    # A failed model gives no canned reply, and the real reason is in the log.
    assert res.engine == "model-failed"
    assert res.variants == []
    assert any("invalid api key" in rec.getMessage() for rec in caplog.records)
