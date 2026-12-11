# Architecture

Cue is four processes with one shared file store. This document explains why the
boundaries are where they are — most of them are forced by iOS.

```
┌──────────────┐   screenshot    ┌──────────────┐
│  Shortcuts   │ ──────────────▶ │   CueShare   │  Vision OCR on device
│  (Back Tap)  │                 │  (extension) │ ─────┐
└──────────────┘                 └──────────────┘      │ text only
                                                        │
┌──────────────┐   settings      ┌──────────────────────▼─────────┐
│  Cue (app)   │ ──────────────▶ │  App Group group.ai.cue.shared │
│              │                 │  UserDefaults + capture.json   │
│ CaptureScreen│ ───────────────▶│  + Darwin notifications        │
│ Intent       │  writes capture └──────────────┬─────────────────┘
└──────────────┘                                │ reads on appear,
                                                │ observes changes
                                 ┌──────────────▼─────────────────┐
                                 │  CueKeyboard (extension)       │
                                 │  drafts · dictates · inserts   │
                                 └──────────────┬─────────────────┘
                                                │ HTTPS, JSON
                                 ┌──────────────▼─────────────────┐
                                 │  Cue server (FastAPI)          │
                                 │  engine · memory · integrations│
                                 └────────────────────────────────┘
```

---

## 1. Why capture is outside the keyboard

`UIInputViewController` runs in a sandbox that has **no screen access** and **no
camera/screenshot API**. There is no entitlement that changes this. So the
screenshot must be produced by something else, and iOS' only sanctioned
user-triggerable route is Shortcuts.

Two capture clients exist because two entry points make sense:

| Entry point | Component | Why |
|---|---|---|
| Back Tap → Shortcut | `CaptureScreenIntent` (App Intent, in the host app) | Fastest. `openAppWhenRun = false` so the phone stays in the app you were in. |
| Share sheet | `CueShare` extension | Works from the Share button, from a screenshot's preview, and on iPads where Back Tap does not exist. |

Both do the same three things:

1. Read the image with **Vision on device** (`VNRecognizeTextRequest`).
2. `POST /vision` with the extracted text (not the image) so the server can
   redact and classify it.
3. `saveCapture(...)` into the App Group, which posts `ai.cue.capture.changed`.

If the server is unreachable, `CaptureScreenIntent` writes the on-device OCR text
anyway with `engine = "ocr"`. Capture degrades, it does not fail.

---

## 2. The App Group is the channel

`group.ai.cue.shared` is the only shared state. It holds:

| Key / file | Written by | Read by |
|---|---|---|
| `cue.serverURL` | Cue app | keyboard, share |
| `cue.apiKey` | Cue app | keyboard, share |
| `cue.style` | Cue app (and keyboard's style picker) | keyboard |
| `cue.userID` | Cue app | keyboard, share |
| `cue.appHint` | Cue app | keyboard, share |
| `cue.proactive` | Cue app | keyboard |
| `cue.hasOnboarded` | Cue app | Cue app |
| `capture.json` | share / App Intent | keyboard |

`capture.json` is a `ScreenCapture`:

```json
{
  "appHint": "WhatsApp",
  "text": "…screen text…",
  "redactions": ["email", "phone"],
  "engine": "llm",
  "createdAt": "2026-12-10T14:03:11Z"
}
```

**Freshness is 120 seconds.** `CueStore.freshCapture()` returns `nil` past that
window. A stale screenshot would produce confident replies to a conversation the
user already left, which is worse than no reply.

Because the extension and the app are separate processes, writes are announced
with Darwin notifications:

- `ai.cue.capture.changed` — a new screenshot is available
- `ai.cue.settings.changed` — server URL, key, or style changed

The keyboard registers for both on `viewDidLoad` and unregisters on
`viewWillDisappear`. Settings changed in the app are live the next time the
keyboard appears — no relaunch.

---

## 3. The keyboard's three-valued state

`KeyboardViewModel.Phase` is not `isLoading: Bool`:

```swift
enum Phase: Equatable {
    case empty      // nothing captured, or capture too old
    case drafting   // request in flight
    case ready(DraftResponse)
    case failed(String)
}
```

An empty bar, a spinner, and an error look identical on a keyboard. The distinction
between "no capture yet" (wait) and "server refused" (fix something) is the
difference between two user actions, so it is modelled explicitly.

`draftTask` is cancelled and replaced on every re-draft (style change, new capture,
retry), so a slow response can never overwrite a newer one.

---

## 4. Why voice needs a web view

`AVAudioEngine.inputNode` **does not work in an app extension**. The node is
unavailable and `start()` fails silently — the classic symptom is a recording UI
that never advances.

WebKit's capture stack is installed in the host process and is not gated the same
way, so:

```
WKWebView getUserMedia
  → AudioContext → ScriptProcessor/AudioWorklet
  → resample to 16 kHz mono
  → Int16 PCM → base64 → postMessage
  → AVAudioPCMBuffer
  → SFSpeechAudioBufferRecognitionRequest
```

`DictationController` owns this. Three details that matter:

- The web view is **attached at 1×1 and effectively transparent**. `isHidden`,
  zero frame, or offscreen all stop capture without an error.
- A **3-second dead-man's switch** ends the session if the web view posts nothing,
  so a wedged web view cannot leave a mic indicator lit forever.
- Recognition is `SFSpeechRecognizer`, **on device**. Audio never leaves the phone;
  only the recognised transcript goes to `POST /voice` for shaping.

---

## 5. Protocol v1

`ios/Shared/Models.swift` and `server/app/models.py` are hand-mirrored. Both carry
`protocol_version = 1`. The rules:

- **Additive changes only within v1.** New optional fields get defaults on both
  sides. A breaking change bumps the version and the client surfaces it rather
  than guessing.
- **Enums are the same strings.** `Style` (`formal|casual|flirty|auto`),
  `Intent`, `ActionKind`.
- **Dates are ISO-8601.** The Swift decoder tries fractional seconds first
  (`cueWithFractional`) then plain, because Python and Swift disagree on
  sub-second precision by default.
- **Every response echoes `request_id` and `latency_ms`**, so the client can log a
  draft without a second call.

---

## 6. Server composition and degradation

`app/main.py` is a composition root. `app/deps.py` picks a backend from settings;
routers never read environment variables.

| Concern | With credentials | Without | Reported as |
|---|---|---|---|
| Reply engine | PydanticAI model (`openai`/`anthropic`/`google`) | deterministic heuristic | `engine` |
| Vision | multimodal model redaction + classification | device OCR text passed through | `vision` |
| Memory | Mem0 | local SQLite (`memory.sqlite3`) | `memory` |
| Integrations | Composio (Gmail, Calendar, Slack…) | fixtures with identical shapes | `integrations` |

`/capabilities` is the contract the client trusts:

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

`voice: true` even with no model, because shaping is local and recognition is on
device. `auth_required` is answered **without** the key — otherwise a client could
not discover that it needs one.

A bad key or an unreachable model throws during construction and is caught; the
server boots on the fallback and `/health` says which one answered.

---

## 7. Security model

- **Text, not pixels.** Screenshots are read on device. The server receives text
  and returns the redaction list it applied.
- **Auth is one shared secret.** `CUE_API_KEY` gates every router except
  `/capabilities`. The client sends `X-Cue-Key` only when the user typed a key;
  empty means open deployment, which is what local dev and CI want.
- **The keyboard never types unsolicited.** Insertion happens in exactly two lines
  in `KeyboardViewController`; the model has no proxy reference.
- **No cookie jar, no URL cache.** `CueClient` uses an ephemeral session — a
  keyboard should not accumulate state across apps.
- **Short timeouts.** 8 s request / 15 s resource. A keyboard waiting behind a
  space bar feels broken; a visible retry is better.

---

## 8. Known limits

- The host app reads `AppleKeyboards` to guess whether the keyboard is enabled.
  It is undocumented but stable; when absent the app says *unknown* rather than
  claiming the keyboard is off.
- No ATS exception is declared for cleartext LAN hosts. Use HTTPS on real devices,
  or `localhost` on the simulator.
- `docs/` previously empty; this file and its siblings are the current reference.
