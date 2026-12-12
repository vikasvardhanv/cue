# Cue HTTP API

The server is a FastAPI app. This document describes protocol **v1**, which is
hand-mirrored between `server/app/models.py` and `ios/Shared/Models.swift`. See
[architecture.md](architecture.md#protocol-v1) for the mirroring rule.

- Interactive docs: `http://localhost:8000/docs`
- OpenAPI JSON: `http://localhost:8000/openapi.json`
- Default base URL used by the app: `http://localhost:8000`
  (`CueStore.defaultServerURL`)

Every response body carries `protocol_version: 1` except the debug helper
`GET /memory/candidate`, which returns a bare `{"keep": bool}`.

## Authentication

One optional shared secret guards the service:

- **Header:** `X-Cue-Key: <value>`
- **Enabled when:** `CUE_API_KEY` is set in the server environment.
- **Unset means open.** The simulator and local demo run with no key.

When the key is enabled and the header is missing or wrong, the server answers:

```http
HTTP/1.1 401 Unauthorized
Content-Type: application/json

{"detail": "missing or invalid X-Cue-Key"}
```

The comparison is constant-time (`hmac.compare_digest`). This is a door lock on
the whole service, not per-user auth.

`GET /capabilities` is deliberately **unauthenticated** so a client can discover
whether a key is required before it has one. Every other route is gated.

## Errors

- `401` — auth failure (above).
- `422` — request validation failure, standard FastAPI `HTTPValidationError`
  shape (`{"detail": [{"loc": [...], "msg": "...", "type": "..."}]}`). Raised for
  bad enums, out-of-range numbers, and the `/vision` source check.
- Endpoint-level failures (a provider error, a refused tool) return **`200`**
  with a result object that says so — never a `500`. A degraded reply beats an
  error in someone's message field.

## Shared enums

### `Style` — response personality

| Value | Label in app | Meaning |
|---|---|---|
| `formal` | Formal | Complete sentences, no slang |
| `casual` | Casual | How you text a friend |
| `flirty` | Flirty | Warm, a little playful |
| `auto` | Auto | Let Cue pick the closest of the three |

### `Intent` — what the other side likely wants

`reply` · `schedule` · `answer_question` · `acknowledge` · `decline` ·
`follow_up` · `unknown`

### `ActionKind` — a one-tap next step

`open_calendar` · `create_event` · `send_email` · `copy_to_clipboard` ·
`show_notes` · `run_tool` · `none`

### `Suggestion.kind` — proactive card type

`meeting` · `email` · `deadline` · `followup` · `habit`

---

## Endpoints

| Method | Path | Auth | Purpose |
|---|---|---|---|
| `GET` | `/health` | yes | Liveness + which backends answered |
| `GET` | `/capabilities` | **no** | Feature discovery from config |
| `POST` | `/draft` | yes | Screen → tap-to-send replies |
| `POST` | `/vision` | yes | Screenshot → redacted text + understanding |
| `POST` | `/voice` | yes | Dictation transcript cleanup |
| `POST` | `/proactive` | yes | Cards the keyboard shows above the keys |
| `GET` | `/memory` | yes | List what Cue remembers about the user |
| `POST` | `/memory` | yes | Store a fact the user asked to keep |
| `GET` | `/memory/candidate` | yes | Debug: would auto-capture keep this sentence? |
| `POST` | `/tools/execute` | yes | Run a provider tool behind a confirmation gate |

`GET /` redirects to `/health` and is excluded from the schema.

---

### `GET /health`

Liveness plus the shape of this deployment. The keyboard calls it on launch.

**Response `200`**

```json
{
  "ok": true,
  "protocol_version": 1,
  "engine": "heuristic",
  "integrations": "stub",
  "memory": "local",
  "version": "0.1.0"
}
```

- `engine` — `heuristic` or `llm` (see [server.md](server.md#which-engine-answers)).
- `integrations` — `stub` or `composio`.
- `memory` — `local` or `mem0`.

---

### `GET /capabilities`

What this build can do, derived from configuration. No auth, no data.

**Response `200`**

```json
{
  "protocol_version": 1,
  "engine": "heuristic",
  "llm": false,
  "vision": false,
  "voice": true,
  "integrations": "stub",
  "integration_connect": false,
  "memory": "local",
  "auth_required": false
}
```

| Field | Derived from | Notes |
|---|---|---|
| `llm` | `engine == "llm"` | True only when a provider **and** its key are set |
| `vision` | same as `llm` | Server-side OCR needs a multimodal model; device OCR always works |
| `voice` | hardcoded `true` | Shaping is local, recognition is on-device |
| `integration_connect` | `bool(COMPOSIO_API_KEY)` | Whether "connect Gmail" can actually do anything |
| `auth_required` | `bool(CUE_API_KEY)` | Whether the client must send `X-Cue-Key` |

The client uses this to hide a capability it cannot use rather than assume it.

---

### `POST /draft`

The endpoint the keyboard hits on every Back Tap (and on the Auto/Formal/Casual/
Flirty tabs). Turns screen text into replies the user sends with one tap.

**Request**

| Field | Type | Default | Notes |
|---|---|---|---|
| `user_id` | string | `"demo"` | Used for memory lookup |
| `style` | `Style` | `"auto"` | |
| `app_hint` | string \| null | `null` | `"WhatsApp"`, `"Gmail"`, `"Slack"`, … |
| `screen_text` | string \| null | `null` | Text the keyboard legitimately sees |
| `image_b64` | string \| null | `null` | Base64 PNG/JPEG, no `data:` prefix |
| `thread_context` | string \| null | `null` | Earlier messages, newline separated |
| `variants` | int `1..5` | `3` | Number of replies to draft |
| `locale` | string | `"en-US"` | |
| `client_time` | ISO-8601 \| null | `null` | |
| `upcoming_event` | string \| null | `null` | Local signal the app already has |

**Response `200` — `DraftResponse`**

```json
{
  "protocol_version": 1,
  "request_id": "b1f2c3",
  "understanding": {
    "app": "WhatsApp",
    "participants": ["Maya"],
    "last_message": "are we still on for tomorrow?",
    "intent": "schedule",
    "tone": "neutral",
    "urgency": 0.4,
    "detected_time": "2026-12-11T15:00:00",
    "topics": ["meeting"],
    "confidence": 0.7
  },
  "variants": [
    {"style": "casual", "text": "Yeah, tomorrow works — 3pm?", "why": "Matches a casual plan-confirm."}
  ],
  "suggested_action": {"kind": "create_event", "label": "Add to Calendar", "payload": {}},
  "proactive": [],
  "memory_used": [{"text": "Prefers 3pm meetings", "score": 0.82, "source": "local"}],
  "engine": "heuristic",
  "latency_ms": 12
}
```

`engine` values:

- `"heuristic"` — no model configured; deterministic local engine.
- `"llm"` — a model drafted the replies.
- `"heuristic-fallback"` — a model was configured but errored; the request still
  succeeded with local replies. This is intentional degradation, not failure.

`latency_ms` is the server-measured draft time. `request_id` is short and opaque.

---

### `POST /agent`

Follows a spoken instruction. This is the endpoint behind the keyboard's Speak key.

Request:

| Field | Type | Notes |
|---|---|---|
| `instruction` | string, required | What the user said. 1 to 2000 characters. |
| `screen_text` | string | OCR text of the last capture. Treated as untrusted content. |
| `app_hint` | string | App name, if the client knows it. Overrides detection. |
| `field_hint` | string | Trait of the focused field: `email`, `url`, `search` or `send`. |
| `thread_context` | string | Text already in the field. |
| `user_id`, `user_name`, `style`, `locale`, `client_time` | | Same as `/draft`. |

Response:

| Field | Type | Notes |
|---|---|---|
| `app`, `app_category`, `app_confidence` | | The detected app. A guess from the screen text and the field trait. |
| `text` | string | Exact text to type into the field. Empty if there is none. |
| `say` | string | One line for the user. |
| `steps` | array | Each tool the agent called: `tool`, `ok`, `summary`. |
| `pending_action` | `SuggestedAction` | An action that changes something. It has not run. The client confirms it with `POST /tools/execute` and `confirm: true`, using `payload.slug` and `payload.arguments`. |
| `engine` | string | `llm`, `heuristic` (no model configured) or `heuristic-fallback` (model failed). |

Tools that only read (calendar, inbox, memory) run during the request. Tools
that send, create, update or delete never run during the request.

### `POST /vision`

Turns what is on screen into text the server is allowed to reason about.

**Request** — one source is required:

| Field | Type | Notes |
|---|---|---|
| `user_id` | string | default `"demo"` |
| `image_b64` | string \| null | Screenshot as base64 |
| `app_hint` | string \| null | |
| `ocr_text` | string \| null | On-device Vision framework OCR |

A model validator rejects the request with `422` when both `image_b64` and
`ocr_text` are empty:

```json
{"detail": [{"loc": ["body"], "msg": "Value error, provide image_b64 or ocr_text", "type": "value_error"}]}
```

**Response `200` — `VisionResponse`**

```json
{
  "protocol_version": 1,
  "understanding": {"app": "Messages", "confidence": 0.55},
  "screen_text": "Maya: are we still on for tomorrow? [redacted card ending 4242]",
  "redactions": ["card number"],
  "engine": "ocr"
}
```

`engine` values:

- `"ocr"` — device-supplied OCR text was used (pixels never left the phone).
- `"vision"` — a multimodal model transcribed the image.
- `"none"` — an image was sent but no model could read it; `screen_text` is `""`.

`redactions` lists what was stripped before the text reached memory, a model, or
the logs (card numbers, OTPs, passwords, bearer tokens). Understanding
confidence is capped at `0.55` here because a single screen has no thread
history.

---

### `POST /voice`

Dictation cleanup. Recognition happens on the phone (`SFSpeechRecognizer`);
this only tidies the transcript. **It never calls a model** — the words come back
unchanged apart from hesitations and punctuation.

**Request**

| Field | Type | Default |
|---|---|---|
| `user_id` | string | `"demo"` |
| `transcript` | string | required |
| `style` | `Style` | `"casual"` |
| `app_hint` | string \| null | `null` |
| `context` | string \| null | `null` |

**Response `200` — `VoiceResponse`**

```json
{
  "protocol_version": 1,
  "text": "Hey, running about ten minutes late.",
  "alternates": ["Hey — running ten minutes late.", "Hey, about ten minutes late."]
}
```

`alternates` are optional re-shapings; the first element of `text` is the one to
insert.

---

### `POST /proactive`

Cards the keyboard shows above the keys — meetings, deadlines, follow-ups.

**Request**

| Field | Type | Default |
|---|---|---|
| `user_id` | string | `"demo"` |
| `app_hint` | string \| null | `null` |
| `limit` | int `1..10` | `3` |

**Response `200` — `ProactiveResponse`**

```json
{
  "protocol_version": 1,
  "suggestions": [
    {
      "id": "meeting-2026-12-11",
      "kind": "meeting",
      "title": "Standup in 10 min",
      "subtitle": "Product sync · 9:30",
      "primary_action": {"kind": "open_calendar", "label": "Open", "payload": {}},
      "expires_at": "2026-12-11T09:30:00Z"
    }
  ]
}
```

---

### `GET /memory`

Everything Cue believes about the user, so they can see and correct it.

**Query**

| Param | Type | Default | Constraint |
|---|---|---|---|
| `user_id` | string | `"demo"` | |
| `limit` | int | `50` | `1..200` |

**Response `200` — `MemoryResponse`**

```json
{
  "protocol_version": 1,
  "facts": [
    {"text": "Prefers 3pm meetings", "score": 1.0, "source": "local"}
  ]
}
```

Facts are newest-first. `source` is `local` or `mem0`. The local backend always
reports `score: 1.0` (it is a straightforward store, not a ranker).

---

### `POST /memory`

Store a fact the user explicitly asked Cue to remember. Explicit saves **skip**
the `should_remember` heuristic — the user said to keep it, so it is kept.

**Request**

| Field | Type | Default |
|---|---|---|
| `user_id` | string | `"demo"` |
| `text` | string | required |
| `metadata` | object | `{}` |

Empty/whitespace `text` is ignored. The response is the updated `MemoryResponse`
for that user (same shape as `GET /memory`), so the client can re-render the
list without a second call.

---

### `GET /memory/candidate`

Debug helper: would automatic capture keep this sentence? The keyboard uses it
to decide whether a snippet is worth posting unsolicited.

**Query**

| Param | Type | Constraint |
|---|---|---|
| `text` | string | `min_length=1` |

**Response `200`**

```json
{"keep": true}
```

The rule (`should_remember`): the text must match the `_KEEP` trigger pattern —
phrases like *my name is*, *I prefer*, *my boss*, *deadline*, *birthday* —
**and** be shorter than 400 characters. Conversation noise returns `false`.

---

### `POST /tools/execute`

Runs a provider tool (Composio slug) through the single execution chokepoint.
The client calls this after the user taps a suggested action's send button.

**Request**

| Field | Type | Default | Notes |
|---|---|---|---|
| `user_id` | string | `"demo"` | |
| `slug` | string | required | e.g. `GMAIL_SEND_EMAIL` |
| `arguments` | object | `{}` | Passed to the provider |
| `confirm` | bool | `false` | Must be `true` for irreversible actions |

**Response `200` — `ToolExecuteResponse`**

Success:

```json
{"protocol_version": 1, "ok": true, "result": {"message_id": "..."}, "error": null, "requires_confirmation": false}
```

Refused, awaiting confirmation:

```json
{"protocol_version": 1, "ok": false, "result": {}, "error": "GMAIL_SEND_EMAIL is irreversible and needs explicit confirmation", "requires_confirmation": true}
```

Provider error (still `200`):

```json
{"protocol_version": 1, "ok": false, "result": {}, "error": "TimeoutError: ...", "requires_confirmation": false}
```

**Irreversibility rule** (`app/services/actions.py`):

- A slug that starts with a read verb — `GET_`, `LIST_`, `SEARCH_`, `FETCH_`,
  `FIND_`, `READ_`, `RETRIEVE_` — is **always allowed**.
- Otherwise a slug containing any of `SEND`, `POST_MESSAGE`, `REPLY`,
  `CREATE_EVENT`, `CREATE_`, `DELETE`, `REMOVE`, `ARCHIVE`, `UPDATE`, `PATCH`,
  `TRANSFER`, `PAY`, `INVITE`, `SHARE`, `PUBLISH`, `MOVE_` (case-insensitive) is
  **irreversible** and refused unless `confirm: true`.
- An empty slug is refused with `"empty tool slug"`.

When refused for confirmation, the app shows a sheet naming exactly what will
happen, then retries with `confirm: true`. Only the slug and outcome are logged;
never the arguments (they hold recipient addresses and message bodies).

---

## Protocol versioning

`PROTOCOL_VERSION = 1` in both `server/app/models.py` and
`ios/Shared/Models.swift`. Within v1, changes are **additive only** — new
optional fields with defaults. A breaking change bumps the version on both
sides in the same commit. See [architecture.md](architecture.md#protocol-v1).
