# Cue server

The FastAPI service behind the keyboard. It turns screen text into styled reply
variants, consults memory, and suggests actions.

Two properties shape everything here:

- **It boots with no credentials.** With an empty environment it still answers
  every endpoint, using a deterministic local engine, SQLite memory, and stub
  integrations. That is the default demo and CI path.
- **Backends are picked by config, not by import.** Routers ask for `get_memory()`
  or `get_integrations()` and get whichever implementation is configured, so a
  router never branches on environment variables.

See [api.md](api.md) for routes and schemas, and
[architecture.md](architecture.md) for how the pieces fit together.

## Requirements

- Python **3.11 or newer** (`requires-python = ">=3.11"` in `pyproject.toml`).
- No database server, no message broker. Local memory is a single SQLite file.

Installed runtime dependencies: `fastapi`, `uvicorn[standard]`, `pydantic`,
`pydantic-settings`, `pydantic-ai-slim[openai]`, `httpx`, `python-multipart`,
`pillow`.

## Install and run

```bash
cd server
python -m venv .venv
./.venv/bin/pip install -e ".[dev]"
./.venv/bin/uvicorn app.main:app --reload --port 8000
```

`python -m app.main` does the same on `127.0.0.1:8000` (see `main.py`).

- Interactive docs: `http://localhost:8000/docs`
- OpenAPI JSON: `http://localhost:8000/openapi.json`
- `GET /` redirects to `/health`.

Optional extras:

```bash
./.venv/bin/pip install -e ".[integrations]"   # composio + mem0ai
```

`[integrations]` installs `composio` and `mem0ai`. Without them the server runs
on stubs. The install is not required to boot — the factories catch a missing
module and fall back.

## Configuration

All settings are optional. Values come from the process environment or a `.env`
file in `server/` (start from `.env.example`). Field names are case-insensitive.

| Variable | Default | Effect |
|---|---|---|
| `LLM_PROVIDER` | `none` | `none`, `openai`, `local`, `anthropic`, or `google`. `none` forces the heuristic engine; `local` points at any OpenAI-compatible server (see below) and needs no cloud key. |
| `LLM_MODEL` | `gpt-4.1-mini` | Model name for the chosen provider. For `local`, whatever name the local server serves. |
| `LLM_BASE_URL` | unset | Base URL for `LLM_PROVIDER=local`, or any OpenAI-compatible gateway (OpenRouter, LM Studio, vLLM). Empty plus `local` defaults to `http://localhost:8080/v1`. Ignored by `openai`/`anthropic`/`google`. |
| `OPENAI_API_KEY` | unset | Enables `LLM_PROVIDER=openai`. |
| `ANTHROPIC_API_KEY` | unset | Enables `LLM_PROVIDER=anthropic`. |
| `GOOGLE_API_KEY` | unset | Enables `LLM_PROVIDER=google`. |
| `VISION_MODEL` | `""` | Multimodal model used to read screenshots. Empty means "reuse `LLM_MODEL`". Only set it when the drafting model cannot see images. |
| `COMPOSIO_API_KEY` | unset | Enables the Composio integrations backend. |
| `COMPOSIO_USER_ID_PREFIX` | `cue_` | Prefix applied to the Composio user id (`cue_<user_id>`). |
| `MEM0_API_KEY` | unset | Enables hosted Mem0 memory. |
| `CUE_DATA_DIR` | `./.data` | Directory created at boot; holds `memory.sqlite3`. |
| `CUE_API_KEY` | unset | Shared secret. Unset means auth is off. |
| `CORS_ORIGINS` | `*` | Comma-separated allow-list; split on `,` with whitespace trimmed. |
| `LOG_LEVEL` | `info` | Standard logging level name. |

### When a model is used

`Settings.llm_enabled` is true when `LLM_PROVIDER` is not `none` **and** the
provider is usable — a cloud provider needs its key, while `local` needs none.

Models are built in `app/deps.py`, not by handing a `"provider:model"` string to
PydanticAI. That distinction is the whole reason this works: `pydantic-settings`
fills `Settings` from `.env` but does **not** write to `os.environ`, and the
provider SDKs read the key from the process environment. Building
`OpenAIChatModel(..., provider=OpenAIProvider(api_key=..., base_url=...))` from
settings passes the credential explicitly, so a key that exists only in `.env`
still reaches the API.

`Settings.model_ref` / `llm_model_ref()` are display strings for `/health` and
logs. They are not call targets; nothing should parse them to make a request.
`engine_name()` returns `llm` when a model object exists, else `heuristic`.

`/draft` reports the engine that actually answered:

| `engine` | Meaning |
|---|---|
| `heuristic` | No model configured, or the model was skipped. |
| `llm` | The model produced the variants. |
| `heuristic-fallback` | A model was configured but the call failed; templates answered instead. |

A failed model call never fails the request — it logs a warning with the real
exception type and message and falls back inside the same response
(`app/services/drafting.py`). Check the log before assuming the model answered;
`engine == "llm"` on a response is the proof, the presence of a key is not.

**Provider package caveat.** The base install pulls the OpenAI extra only. To use
`anthropic` or `google`, install that provider's PydanticAI extra as well, e.g.
`pip install "pydantic-ai-slim[anthropic]"`. The `local` provider reuses the
OpenAI transport, so it works from the base install.

### Local models (MLX, llama.cpp, Ollama, LM Studio)

`LLM_PROVIDER=local` talks to any server that speaks the OpenAI chat-completions
API. Nothing else in the app changes: `/draft`, `/vision`, `/health` and the
iOS client behave exactly as they do against a hosted provider.

```bash
pip install mlx-lm
mlx_lm.server --model mlx-community/Llama-3.2-3B-Instruct-4bit
# serves http://localhost:8080/v1
```

```bash
# server/.env
LLM_PROVIDER=local
LLM_MODEL=mlx-community/Llama-3.2-3B-Instruct-4bit
LLM_BASE_URL=http://localhost:8080/v1   # optional; this is the default
```

Rules of thumb:

- **MLX runs on the Mac, not the iPhone.** Apple silicon only. The phone reaches
  it over the network, so `LLM_BASE_URL` must be an address the device can see.
- **The simulator** can use `http://localhost:8080/v1` directly.
- **A real device** needs a LAN IP (`http://192.168.x.x:8080/v1`) and an ATS
  exception for cleartext HTTP, or — simpler and stricter — an HTTPS tunnel.
  Without one of those the request is blocked before it leaves the phone.
- **Small models are text-only.** A 3B local model cannot read a screenshot, so
  leave `VISION_MODEL` empty (it then reuses `LLM_MODEL`) and let iOS send its
  on-device Vision OCR text instead. Image understanding still needs a
  multimodal model.

### What Apple gives you on-device (and what it does not)

Three different things are easy to conflate. Only the first is already in use:

| Capability | Framework | What it does here |
|---|---|---|
| Text recognition | `Vision` | Already used by iOS (`ios/Shared/OCR.swift`). Reads the screen's text and sends it as `screen_text`, so no server is needed just to get the words. |
| On-device LLM | `FoundationModels` | iOS 26+/Xcode 27 `SystemLanguageModel`. A ~3B text model that runs on the phone. Text only — no image input. |
| Local model server | MLX / llama.cpp | Runs on the Mac or a dev machine, not the phone. Reached through `LLM_PROVIDER=local`. |

Apple does not ship an on-device vision-language model. "Best vision" on the
phone is therefore OCR plus whatever multimodal model the server is configured
with; there is no local substitute for the second half.

## Backends

Both factories are cached (`lru_cache`) because the local store holds an open
SQLite connection and Composio holds a session pool. Settings are read once per
process — restart after changing `.env`.

### Memory

| Backend | `.name` | Selected when |
|---|---|---|
| `LocalMemory` | `local` | Default, or `MEM0_API_KEY` unset/unusable. |
| `Mem0Memory` | `mem0` | `MEM0_API_KEY` set and the client constructs. |

Local memory is SQLite plus token scoring. It stores facts per `user_id`,
deduplicates case-insensitively, and ranks by token overlap and 45-day recency.
The file is `$CUE_DATA_DIR/memory.sqlite3`, created at boot by
`settings.ensure_data_dir()`.

### Integrations

| Backend | `.name` | Selected when |
|---|---|---|
| `StubIntegrations` | `stub` | Default, or `COMPOSIO_API_KEY` unset/unusable. |
| `ComposioIntegrations` | `composio` | `COMPOSIO_API_KEY` set and the client constructs. |

Composio is scoped to two toolkits, `gmail` and `googlecalendar`, under user id
`"{COMPOSIO_USER_ID_PREFIX}{user_id}"`. Network, auth, and "not connected"
failures return an empty list rather than raising, so a degraded calendar shows
nothing instead of an error.

`StubIntegrations` returns fixed, realistically shaped fixtures (a standup, a
flight, an intro email) so the UI can be built and tested without accounts.

## What the server reports about itself

- `GET /capabilities` — unauthenticated. `engine`, `llm`, `vision`, `voice`,
  `integrations`, `integration_connect`, `memory`, `auth_required`,
  `protocol_version`.
  - `vision` mirrors `llm` (server-side OCR needs a multimodal model).
  - `voice` is always `true` (shaping is local; recognition is on-device).
  - `integration_connect` is true only when `COMPOSIO_API_KEY` is set.
- `GET /health` — auth-gated. Returns `ok`, `protocol_version`, `engine`,
  `integrations`, `memory`, `version`.

At boot the server logs one line, then a hint when no model is configured:

```
INFO app.main: cue 0.1.0 ready: engine=heuristic memory=local integrations=stub auth=off
INFO app.main: no model configured: /draft will answer with the heuristic engine
```

No key material is ever logged.

## Auth and CORS

`CUE_API_KEY` is one shared secret, not per-user auth. When set, every route
except `/capabilities` requires `X-Cue-Key` and compares it with
`hmac.compare_digest`. A missing or wrong key is `401`.

CORS uses `CORS_ORIGINS` split on commas, falling back to `*`. `allow_credentials`
is always `False`; the keyboard sends a header, not a cookie.

## Data directory

```
server/.data/
└── memory.sqlite3   # local facts, one row per remembered sentence
```

One SQLite connection per process. For multi-worker deployments, each worker
opens the same file; for real concurrency, point `MEM0_API_KEY` at hosted memory
instead. Nothing else is written to disk.

## Testing and linting

```bash
cd server
./.venv/bin/python -m pytest -q     # 224 passed
./.venv/bin/ruff check .
```

Tests call `reset_deps()` to clear the cached settings and backends between
cases. `asyncio_mode = "auto"` is configured in `pyproject.toml`.

## Deployment notes

- **Set config through the environment.** Do not hardcode a host, port, or API
  key. Platforms such as Coolify or a container host should inject
  `CUE_API_KEY`, provider keys, and `CORS_ORIGINS`.
- **Serve over HTTPS for real devices.** iOS has no App Transport Security
  exception for cleartext HTTP in this project, so a physical phone cannot reach
  a plain `http://` LAN address. The simulator allows `localhost`. Terminate TLS
  at a proxy or use a tunnel.
- **Run a single worker** unless memory is hosted. The local store is one SQLite
  file and the factories are per-process caches.
- **No Dockerfile is included.** The install is
  `pip install -e .` plus `uvicorn app.main:app --host 0.0.0.0 --port 8000`.
- `CUE_API_KEY` unset is a development convenience. Set it on any host that is
  reachable from outside your machine.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `engine: llm` but drafts look templated | Provider extra not installed, or a bad key | Install the provider extra and check the warning in the log |
| `memory: local` with `MEM0_API_KEY` set | Mem0 client failed to construct | Check the key and `pip install -e ".[integrations]"` |
| `integrations: stub` with a Composio key | Missing `composio` package or bad key | Install the extra; the factory falls back silently |
| `401` on every route | `CUE_API_KEY` is set | Send `X-Cue-Key` |
| Settings changes ignored | `lru_cache` holds the first read | Restart the process |
| Device can't reach the server | Cleartext HTTP blocked by ATS | Use HTTPS or the simulator |
