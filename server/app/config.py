"""Runtime configuration. Everything is optional so the demo boots with no keys."""

from __future__ import annotations

from functools import lru_cache
from pathlib import Path

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_file=".env", env_file_encoding="utf-8", extra="ignore", case_sensitive=False
    )

    # none | openai | local | anthropic | google
    # "local" is any OpenAI-compatible server on LLM_BASE_URL (mlx_lm.server,
    # llama.cpp, Ollama, LM Studio). It needs no cloud key.
    llm_provider: str = "none"
    # Haiku 5.5 serves every server-side model call: reply drafts, the Speak
    # agent with its calendar, mail and app tools, and screenshot reading.
    llm_model: str = "claude-haiku-5-5"
    llm_base_url: str | None = None
    openai_api_key: str | None = None
    anthropic_api_key: str | None = None
    google_api_key: str | None = None

    # Screenshot transcription. Empty means "same model as LLM_MODEL".
    vision_model: str = ""

    composio_api_key: str | None = None
    composio_user_id_prefix: str = "cue_"

    # The keyboard owner's name — used to distinguish "you" from other people in
    # the thread so replies know who is sending and who you are replying to.
    # Set CUE_USER_NAME=YourName in .env or the environment.
    user_name: str | None = None

    # Model calls one user may make per calendar month (UTC). Counted in
    # Postgres when DATABASE_URL is set. Past the cap the server answers 429.
    cue_monthly_model_cap: int = 2000

    mem0_api_key: str | None = None
    # Postgres for users, contacts, facts and the request log. Wins over Mem0.
    database_url: str | None = None

    cue_data_dir: Path = Path("./.data")
    cue_api_key: str | None = None
    # Fixture calendar and email for demos. Off on any deployment real users reach.
    cue_demo_data: bool = True

    cors_origins: str = "*"
    log_level: str = "info"

    @property
    def llm_enabled(self) -> bool:
        if self.llm_provider == "none":
            return False
        if self.llm_provider == "local":
            # An OpenAI-compatible server on the LAN needs no cloud credential.
            return True
        key = {
            "openai": self.openai_api_key,
            "anthropic": self.anthropic_api_key,
            "google": self.google_api_key,
        }.get(self.llm_provider)
        return bool(key)

    @property
    def model_ref(self) -> str:
        """PydanticAI model reference, e.g. 'openai:gpt-4.1-mini'.

        Display only. Passing this string to PydanticAI would make the SDK look
        the key up in ``os.environ``, which ``pydantic-settings`` never fills.
        Use ``deps.get_model()`` for an actual call.
        """
        return f"{self.llm_provider}:{self.llm_model}"

    @property
    def vision_model_name(self) -> str:
        """Screenshot model name. Falls back to the drafting model."""
        return self.vision_model or self.llm_model

    @property
    def cors_list(self) -> list[str]:
        return [o.strip() for o in self.cors_origins.split(",") if o.strip()]

    def ensure_data_dir(self) -> Path:
        self.cue_data_dir.mkdir(parents=True, exist_ok=True)
        return self.cue_data_dir


@lru_cache
def get_settings() -> Settings:
    return Settings()
