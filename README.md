# Cue

A keyboard that reads what is on your screen and drafts the reply before you start
typing.

Cue is three pieces that share one small state store:

| Piece | What it is | Where |
|---|---|---|
| **Cue** | iOS host app. Enables the keyboard, points it at a server, shows whether the server is alive. | `ios/Cue` |
| **CueKeyboard** | The actual keyboard extension. Lives inside every text field. Drafts, dictates, inserts. | `ios/CueKeyboard` |
| **CueShare** | Share extension. Receives a screenshot, reads it with on-device Vision, writes the text where the keyboard can see it. | `ios/CueShare` |
| **Cue server** | FastAPI service. Turns screen text into styled reply variants, memory, and suggested actions. | `server` |

The keyboard extension is the product. The other two exist to switch it on and to
feed it context.

---

## How it works, in one paragraph

A keyboard extension cannot see the screen and cannot start an `AVAudioEngine`. So
Cue splits the job:

1. **Capture happens outside the keyboard.** Back Tap runs a Shortcut that takes a
   screenshot and shares it to CueShare. With the server engine, the screenshot
   and the on-device Vision text go to the server, where the model writes a
   transcript that says who sent each message. The server redacts that text and
   does not store the image. With an on-device engine nothing leaves the phone.
2. **The text lands in an App Group** (`group.ai.cue.shared`) and a Darwin
   notification wakes whatever is listening.
3. **The keyboard sees it immediately.** Next time it appears it drafts against the
   capture — three variants in the style you picked, a suggested action, and
   relevant memory.
4. **Audio takes a detour.** The keyboard hosts a 1×1 `WKWebView` and captures via
   `getUserMedia`, resamples to 16 kHz, and feeds `SFSpeechRecognizer`. Recognition
   is on device; no audio leaves the phone.

Nothing is typed into a message without the user tapping it.

---

## Prerequisites

- **macOS** with **Xcode 27** (verified with 27.0 / 27A266a)
- **iOS 17.0** or later on the device or simulator
- **Python 3.11+** for the server
- **[XcodeGen]** if you want to regenerate `Cadence.xcodeproj` from `ios/project.yml`
  (`brew install xcodegen`). The project is already checked in, so this is optional
  unless you change targets.

---

## Quickstart

### 1. Server

```bash
cd server
python3 -m venv .venv
./.venv/bin/pip install -e ".[dev]"
cp .env.example .env            # optional — every value has a working default
./.venv/bin/uvicorn app.main:app --reload --port 8000
```

Check it:

```bash
curl -s localhost:8000/capabilities | python3 -m json.tool
```

With no keys configured the server runs the deterministic local engine, SQLite
memory, and stubbed integrations. That is enough for the full keyboard demo. For
real model output set `LLM_PROVIDER`, and for Gmail/Calendar/Slack set
`COMPOSIO_API_KEY`. See [docs/server.md](docs/server.md).

### 2. iOS app

```bash
cd ios
xcodegen generate               # only if you changed project.yml
open Cadence.xcodeproj
```

Select the **Cadence** scheme and run. Then in the app:

1. **Keyboard** card → follow the link to Settings → General → Keyboard → Keyboards
   → Add New Keyboard → **Cue**.
2. **Server** card → confirm the address (`http://localhost:8000` on the simulator).
   Tap **Test connection**; it should say *online* and name the engine.
3. **Style** card → pick a default voice (Formal, Casual, Flirty, or Auto to let Cue choose).
4. **Capture** card → add the Back Tap shortcut (below).

### 3. Turn on the keyboard

Settings → General → Keyboard → Keyboards → **Add New Keyboard** → **Cue**.

Inside the keyboard, the globe key switches to it. Cue requests **Open Access**
because it needs the network to reach your server — without it the keyboard can
only work offline.

### 4. Capture the screen

A keyboard extension cannot take a screenshot, so the screen is read just before
you type. There are two routes.

**No shortcut needed (works immediately).**

1. Take a normal screenshot (Side + Volume Up).
2. Tap the thumbnail, then tap **Share**.
3. Pick **Cue** in the share sheet. Cue reads the screen, redacts it, and keeps
   the text for the keyboard.

**One double-tap, with a shortcut.**

1. In **Shortcuts**: **+** → search **Cue** → **Apps → Cue → Capture Screen with
   Cue**. (The action is called *Capture Screen with Cue*.)
2. Add **Take Screenshot** above it and set the Cue action's *Screenshot* field to
   the output of *Take Screenshot*. You do **not** need *Save to Recents*.
3. Shortcuts → **Automation** → **+** → **Personal Automation** → **Back Tap** →
   **Double Tap** → **Shortcuts** → the shortcut you just made. Turn off *Ask
   Before Running*.

Now: double-tap the back of the phone, open any message, and tap into the field.
The replies are already waiting.

> **On a real device** the app has no ATS exception for cleartext LAN addresses.
> Use `https://` with a reachable host, or put the server behind a tunnel. The
> simulator can use `http://localhost` directly.

---

## Repository layout

```
my-keyboard/
├── ios/
│   ├── project.yml                  # single source of truth for the 3 targets
│   ├── Cadence.xcodeproj                # generated
│   ├── Shared/                      # compiled into all three targets
│   │   ├── Models.swift             # protocol v1 wire types
│   │   ├── CueClient.swift          # the only HTTP layer
│   │   ├── CueStore.swift           # App Group + Darwin notifications
│   │   └── ScreenTextRecognizer.swift
│   ├── Cue/                         # host app + CaptureScreenIntent
│   ├── CueKeyboard/                 # keyboard extension + DictationController
│   ├── CueShare/                    # share extension
│   └── Config/                      # Info.plists + entitlements
├── server/
│   ├── app/
│   │   ├── main.py                  # composition root, CORS, routers
│   │   ├── config.py                # pydantic-settings, everything optional
│   │   ├── models.py                # protocol v1, mirrors Models.swift
│   │   ├── routers/                 # draft, vision, voice, proactive, …
│   │   ├── services/                # engine, memory, integrations, vision
│   │   └── security.py              # optional X-Cue-Key gate
│   └── tests/                       # 224 tests, all offline
└── docs/
    ├── architecture.md              # the three processes and how they talk
    ├── api.md                       # every route and its schema
    └── server.md                    # configuration, backends, deployment
```

---

## Tests

```bash
cd server && ./.venv/bin/python -m pytest -q     # 224 passed
```

The server suite runs fully offline — no network, no keys, no model calls.

---

## Design rules the code follows

These are load-bearing; most of the unusual choices trace back to one of them.

- **One place text is inserted.** `KeyboardViewController` owns the only two calls
  to `insertText` / `deleteBackward`. The view model holds no reference to
  `textDocumentProxy`, so "did the keyboard type something the user did not choose"
  has exactly two places to audit.
- **The server never blocks boot.** Missing or broken credentials fall back to
  local implementations. `/health` reports which engine actually answered rather
  than what was configured.
- **Capabilities are reported, not assumed.** The client calls `/capabilities` on
  launch and hides the voice chip or the "connect Gmail" prompt when the deployment
  cannot serve them.
- **Failures are visible.** A dead web view, a denied microphone, or a refused key
  each end as a sentence on screen, never as a spinner that never stops.
- **The server engine reads the screenshot.** The model needs the bubble layout to
  tell the user's messages from the other person's. The image is used for that
  one read and is not stored. The on-device engines send nothing.

---

## License

Not yet specified. Treat as private until a license is added.

[XcodeGen]: https://github.com/yonaskolb/XcodeGen
