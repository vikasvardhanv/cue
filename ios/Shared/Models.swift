//
//  Models.swift
//  Cue
//
//  A one-for-one mirror of `server/app/models.py`.
//
//  Two rules, both learned the hard way on the server:
//
//  1. Field names are written out in `CodingKeys` rather than derived from
//     `convertFromSnakeCase`. The conversion is lossy for names like
//     `image_b64`, and a silent mismatch here shows up as "the keyboard just
//     does nothing" rather than a compile error.
//  2. Every enum decodes to a fallback instead of throwing. A server that
//     grows a new `ActionKind` must not blank the suggestion bar. Display code
//     therefore never switches exhaustively over a decoded enum.
//

import Foundation

enum CueProtocol {
    /// Mirrors `PROTOCOL_VERSION` in `server/app/models.py`.
    static let version = 1
    static let appGroup = "group.com.viktron.cadence"
}

// MARK: - Enums

enum Style: String, Codable, CaseIterable, Identifiable, Sendable {
    case formal
    case casual
    case flirty
    case auto

    var id: String { rawValue }

    var label: String {
        switch self {
        case .formal: return "Formal"
        case .casual: return "Casual"
        case .flirty: return "Flirty"
        case .auto: return "Auto"
        }
    }

    /// Shown under the style picker so the choice is not a mystery.
    var hint: String {
        switch self {
        case .formal: return "Complete sentences, no slang"
        case .casual: return "How you text a friend"
        case .flirty: return "Warm, a little playful"
        case .auto: return "Let Cadence pick one of each"
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Style(rawValue: raw) ?? .auto
    }
}

/// Which brain drafts replies. Stored in the App Group so the keyboard and the
/// app agree, but only the app can honour `.localModel` — an extension cannot
/// hold multi-gigabyte weights, so the keyboard quietly uses Apple on-device
/// instead of trying.
enum CueEngine: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Apple Intelligence, then the keyboard's own heuristics. No download.
    case apple
    /// An MLX model downloaded inside the app. Everything stays on the phone.
    case localModel
    /// A Cue server the user runs, on the Mac or anywhere else.
    case server

    var id: String { rawValue }

    var label: String {
        switch self {
        case .apple: return "On this iPhone"
        case .localModel: return "Downloaded model"
        case .server: return "Cadence service"
        }
    }

    var hint: String {
        switch self {
        case .apple: return "Apple Intelligence. Nothing to download."
        case .localModel: return "Runs offline in the app. Pick a model below."
        case .server: return "Needs the Mac or server running."
        }
    }
}

enum Intent: String, Codable, Sendable {
    case reply
    case schedule
    case answerQuestion = "answer_question"
    case acknowledge
    case decline
    case followUp = "follow_up"
    case unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Intent(rawValue: raw) ?? .unknown
    }

    var label: String {
        switch self {
        case .reply: return "Reply"
        case .schedule: return "Scheduling"
        case .answerQuestion: return "Question"
        case .acknowledge: return "Acknowledge"
        case .decline: return "Decline"
        case .followUp: return "Follow up"
        case .unknown: return "Unclear"
        }
    }
}

enum ActionKind: String, Codable, Sendable {
    case openCalendar = "open_calendar"
    case createEvent = "create_event"
    case sendEmail = "send_email"
    case copyToClipboard = "copy_to_clipboard"
    case showNotes = "show_notes"
    case runTool = "run_tool"
    case none

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ActionKind(rawValue: raw) ?? .none
    }

    /// Glyph only — the human label comes from the server (`label`), because the
    /// server knows what the action will actually do in this thread.
    var symbol: String {
        switch self {
        case .openCalendar: return "calendar"
        case .createEvent: return "calendar.badge.plus"
        case .sendEmail: return "paperplane"
        case .copyToClipboard: return "doc.on.doc"
        case .showNotes: return "note.text"
        case .runTool: return "bolt"
        case .none: return "sparkles"
        }
    }
}

enum SuggestionKind: String, Codable, Sendable {
    case meeting
    case email
    case deadline
    case followup
    case habit

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = SuggestionKind(rawValue: raw) ?? .meeting
    }

    var symbol: String {
        switch self {
        case .meeting: return "person.2"
        case .email: return "envelope"
        case .deadline: return "clock"
        case .followup: return "arrow.uturn.forward"
        case .habit: return "repeat"
        }
    }
}

// MARK: - Arbitrary JSON

/// `SuggestedAction.payload` is `dict[str, Any]` on the server. Decoding it into
/// `[String: Any]` is not `Codable`, so it comes across as this small tree and
/// the two or three keys the UI actually reads get typed accessors.
enum JSONValue: Codable, Hashable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .null
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        if case .number(let value) = self { return value == value.rounded() ? String(Int(value)) : String(value) }
        if case .bool(let value) = self { return value ? "true" : "false" }
        return nil
    }

    var intValue: Int? {
        if case .number(let value) = self { return Int(value) }
        if case .string(let value) = self { return Int(value) }
        return nil
    }
}

extension Dictionary where Key == String, Value == JSONValue {
    func text(_ key: String) -> String? { self[key]?.stringValue }
    func int(_ key: String) -> Int? { self[key]?.intValue }
}

// MARK: - Core value types

struct Variant: Codable, Identifiable, Hashable, Sendable {
    let style: Style
    let text: String
    let why: String

    var id: String { "\(style.rawValue)-\(text)" }

    enum CodingKeys: String, CodingKey {
        case style, text, why
    }

    init(style: Style, text: String, why: String) {
        self.style = style
        self.text = text
        self.why = why
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        style = try c.decodeIfPresent(Style.self, forKey: .style) ?? .auto
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        why = try c.decodeIfPresent(String.self, forKey: .why) ?? ""
    }
}

struct SuggestedAction: Codable, Hashable, Sendable {
    let kind: ActionKind
    let label: String
    let payload: [String: JSONValue]

    enum CodingKeys: String, CodingKey { case kind, label, payload }

    init(kind: ActionKind = .none, label: String = "", payload: [String: JSONValue] = [:]) {
        self.kind = kind
        self.label = label
        self.payload = payload
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(ActionKind.self, forKey: .kind) ?? .none
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        payload = try c.decodeIfPresent([String: JSONValue].self, forKey: .payload) ?? [:]
    }

    var isActionable: Bool { kind != .none && !label.isEmpty }
}

struct Understanding: Codable, Hashable, Sendable {
    let app: String?
    let user: String?
    let sender: String?
    let recipient: String?
    let participants: [String]
    let lastMessage: String
    let intent: Intent
    let tone: String
    let urgency: Double
    let detectedTime: String?
    let topics: [String]
    let confidence: Double

    enum CodingKeys: String, CodingKey {
        case app, user, sender, recipient, participants
        case lastMessage = "last_message"
        case intent, tone, urgency
        case detectedTime = "detected_time"
        case topics, confidence
    }

    static let empty = Understanding(
        app: nil, user: nil, sender: nil, recipient: nil, participants: [], lastMessage: "", intent: .reply,
        tone: "neutral", urgency: 0.3, detectedTime: nil, topics: [], confidence: 0.5
    )

    init(app: String?, user: String?, sender: String?, recipient: String?, participants: [String], lastMessage: String, intent: Intent,
         tone: String, urgency: Double, detectedTime: String?, topics: [String], confidence: Double) {
        self.app = app
        self.user = user
        self.sender = sender
        self.recipient = recipient
        self.participants = participants
        self.lastMessage = lastMessage
        self.intent = intent
        self.tone = tone
        self.urgency = urgency
        self.detectedTime = detectedTime
        self.topics = topics
        self.confidence = confidence
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        app = try c.decodeIfPresent(String.self, forKey: .app)
        user = try c.decodeIfPresent(String.self, forKey: .user)
        sender = try c.decodeIfPresent(String.self, forKey: .sender)
        recipient = try c.decodeIfPresent(String.self, forKey: .recipient)
        participants = try c.decodeIfPresent([String].self, forKey: .participants) ?? []
        lastMessage = try c.decodeIfPresent(String.self, forKey: .lastMessage) ?? ""
        intent = try c.decodeIfPresent(Intent.self, forKey: .intent) ?? .reply
        tone = try c.decodeIfPresent(String.self, forKey: .tone) ?? "neutral"
        urgency = try c.decodeIfPresent(Double.self, forKey: .urgency) ?? 0.3
        detectedTime = try c.decodeIfPresent(String.self, forKey: .detectedTime)
        topics = try c.decodeIfPresent([String].self, forKey: .topics) ?? []
        confidence = try c.decodeIfPresent(Double.self, forKey: .confidence) ?? 0.5
    }
}

struct Suggestion: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let kind: SuggestionKind
    let title: String
    let subtitle: String
    let primaryAction: SuggestedAction
    let expiresAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, kind, title, subtitle
        case primaryAction = "primary_action"
        case expiresAt = "expires_at"
    }

    init(id: String, kind: SuggestionKind, title: String, subtitle: String,
         primaryAction: SuggestedAction, expiresAt: Date? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.primaryAction = primaryAction
        self.expiresAt = expiresAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        kind = try c.decodeIfPresent(SuggestionKind.self, forKey: .kind) ?? .meeting
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        primaryAction = try c.decodeIfPresent(SuggestedAction.self, forKey: .primaryAction) ?? SuggestedAction()
        expiresAt = try c.decodeIfPresent(Date.self, forKey: .expiresAt)
    }
}

struct MemoryHit: Codable, Identifiable, Hashable, Sendable {
    let text: String
    let score: Double
    let source: String

    var id: String { "\(source)-\(text)" }

    enum CodingKeys: String, CodingKey { case text, score, source }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        score = try c.decodeIfPresent(Double.self, forKey: .score) ?? 0
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "mem0"
    }
}

// MARK: - Requests

struct DraftRequest: Codable, Sendable {
    var userID: String = "demo"
    var userName: String?
    var style: Style = .auto
    var appHint: String?
    var fieldHint: String?
    var screenText: String?
    var imageB64: String?
    var threadContext: String?
    var variants: Int = 3
    var locale: String = "en-US"
    var clientTime: Date?
    var upcomingEvent: String?

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case userName = "user_name"
        case style
        case appHint = "app_hint"
        case fieldHint = "field_hint"
        case screenText = "screen_text"
        case imageB64 = "image_b64"
        case threadContext = "thread_context"
        case variants, locale
        case clientTime = "client_time"
        case upcomingEvent = "upcoming_event"
    }
}

/// A spoken instruction for the agent, plus what the keyboard can see.
struct AgentRequest: Codable, Sendable {
    var userID: String = "demo"
    var userName: String?
    var instruction: String
    var style: Style = .auto
    var appHint: String?
    var fieldHint: String?
    var screenText: String?
    var threadContext: String?
    var locale: String = "en-US"
    var clientTime: Date?

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case userName = "user_name"
        case instruction, style
        case appHint = "app_hint"
        case fieldHint = "field_hint"
        case screenText = "screen_text"
        case threadContext = "thread_context"
        case locale
        case clientTime = "client_time"
    }
}

struct AgentResponse: Codable, Sendable {
    let app: String?
    let text: String
    let say: String
    let pendingAction: SuggestedAction
    let engine: String

    enum CodingKeys: String, CodingKey {
        case app, text, say
        case pendingAction = "pending_action"
        case engine
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        app = try c.decodeIfPresent(String.self, forKey: .app)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        say = try c.decodeIfPresent(String.self, forKey: .say) ?? ""
        pendingAction = try c.decodeIfPresent(SuggestedAction.self, forKey: .pendingAction) ?? SuggestedAction()
        engine = try c.decodeIfPresent(String.self, forKey: .engine) ?? "heuristic"
    }
}

struct VisionRequest: Codable, Sendable {
    var userID: String = "demo"
    var imageB64: String?
    var appHint: String?
    var ocrText: String?
    /// Asks the service to write replies in the same request as the read.
    var draft: DraftRequest?

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case imageB64 = "image_b64"
        case appHint = "app_hint"
        case ocrText = "ocr_text"
        case draft
    }
}

struct VoiceRequest: Codable, Sendable {
    var userID: String = "demo"
    var transcript: String
    var style: Style = .casual
    var appHint: String?
    var context: String?

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case transcript, style
        case appHint = "app_hint"
        case context
    }
}

struct ProactiveRequest: Codable, Sendable {
    var userID: String = "demo"
    var appHint: String?
    var limit: Int = 3

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case appHint = "app_hint"
        case limit
    }
}

struct ToolExecuteRequest: Codable, Sendable {
    var userID: String = "demo"
    var slug: String
    var arguments: [String: JSONValue] = [:]
    var confirm: Bool = false

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case slug, arguments, confirm
    }
}

struct MemoryAddRequest: Codable, Sendable {
    var userID: String = "demo"
    var text: String
    var metadata: [String: JSONValue] = [:]

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case text, metadata
    }
}

// MARK: - Responses

struct DraftResponse: Codable, Sendable {
    let protocolVersion: Int
    let requestID: String
    let understanding: Understanding
    let variants: [Variant]
    let suggestedAction: SuggestedAction
    let proactive: [Suggestion]
    let memoryUsed: [MemoryHit]
    let engine: String
    let latencyMS: Int

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case requestID = "request_id"
        case understanding, variants
        case suggestedAction = "suggested_action"
        case proactive
        case memoryUsed = "memory_used"
        case engine
        case latencyMS = "latency_ms"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        protocolVersion = try c.decodeIfPresent(Int.self, forKey: .protocolVersion) ?? CueProtocol.version
        requestID = try c.decodeIfPresent(String.self, forKey: .requestID) ?? UUID().uuidString
        understanding = try c.decodeIfPresent(Understanding.self, forKey: .understanding) ?? .empty
        variants = try c.decodeIfPresent([Variant].self, forKey: .variants) ?? []
        suggestedAction = try c.decodeIfPresent(SuggestedAction.self, forKey: .suggestedAction) ?? SuggestedAction()
        proactive = try c.decodeIfPresent([Suggestion].self, forKey: .proactive) ?? []
        memoryUsed = try c.decodeIfPresent([MemoryHit].self, forKey: .memoryUsed) ?? []
        engine = try c.decodeIfPresent(String.self, forKey: .engine) ?? "heuristic"
        latencyMS = try c.decodeIfPresent(Int.self, forKey: .latencyMS) ?? 0
    }
}

struct VisionResponse: Codable, Sendable {
    let protocolVersion: Int
    let understanding: Understanding
    let screenText: String
    let redactions: [String]
    let engine: String
    let drafted: DraftResponse?

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case understanding
        case screenText = "screen_text"
        case redactions, engine, drafted
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        protocolVersion = try c.decodeIfPresent(Int.self, forKey: .protocolVersion) ?? CueProtocol.version
        understanding = try c.decodeIfPresent(Understanding.self, forKey: .understanding) ?? .empty
        screenText = try c.decodeIfPresent(String.self, forKey: .screenText) ?? ""
        redactions = try c.decodeIfPresent([String].self, forKey: .redactions) ?? []
        engine = try c.decodeIfPresent(String.self, forKey: .engine) ?? "ocr"
        drafted = try? c.decodeIfPresent(DraftResponse.self, forKey: .drafted)
    }
}

struct VoiceResponse: Codable, Sendable {
    let protocolVersion: Int
    let text: String
    let alternates: [String]

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case text, alternates
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        protocolVersion = try c.decodeIfPresent(Int.self, forKey: .protocolVersion) ?? CueProtocol.version
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        alternates = try c.decodeIfPresent([String].self, forKey: .alternates) ?? []
    }
}

struct ProactiveResponse: Codable, Sendable {
    let protocolVersion: Int
    let suggestions: [Suggestion]

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case suggestions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        protocolVersion = try c.decodeIfPresent(Int.self, forKey: .protocolVersion) ?? CueProtocol.version
        suggestions = try c.decodeIfPresent([Suggestion].self, forKey: .suggestions) ?? []
    }
}

struct MemoryResponse: Codable, Sendable {
    let protocolVersion: Int
    let facts: [MemoryHit]

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case facts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        protocolVersion = try c.decodeIfPresent(Int.self, forKey: .protocolVersion) ?? CueProtocol.version
        facts = try c.decodeIfPresent([MemoryHit].self, forKey: .facts) ?? []
    }
}

struct ToolExecuteResponse: Codable, Sendable {
    let protocolVersion: Int
    let ok: Bool
    let result: [String: JSONValue]
    let error: String?
    let requiresConfirmation: Bool

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case ok, result, error
        case requiresConfirmation = "requires_confirmation"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        protocolVersion = try c.decodeIfPresent(Int.self, forKey: .protocolVersion) ?? CueProtocol.version
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        result = try c.decodeIfPresent([String: JSONValue].self, forKey: .result) ?? [:]
        error = try c.decodeIfPresent(String.self, forKey: .error)
        requiresConfirmation = try c.decodeIfPresent(Bool.self, forKey: .requiresConfirmation) ?? false
    }
}

struct HealthResponse: Codable, Sendable {
    let ok: Bool
    let protocolVersion: Int
    let engine: String
    let integrations: String
    let memory: String
    let version: String

    enum CodingKeys: String, CodingKey {
        case ok
        case protocolVersion = "protocol_version"
        case engine, integrations, memory, version
    }
}

/// `/capabilities` is intentionally a loose bag: it is the endpoint a client
/// calls to discover what this deployment can do, so a newer server adding a
/// flag must not break an older keyboard.
struct Capabilities: Codable, Sendable {
    let protocolVersion: Int
    let engine: String
    /// The model behind the server, e.g. `local:mlx-community/Qwen2.5-7B-Instruct-4bit`.
    /// Empty when the deployment has no model, or when it predates this field.
    let model: String
    let llm: Bool
    let vision: Bool
    let voice: Bool
    let integrations: String
    let integrationConnect: Bool
    let memory: String
    let authRequired: Bool

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case engine, model, llm, vision, voice, integrations
        case integrationConnect = "integration_connect"
        case memory
        case authRequired = "auth_required"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        protocolVersion = try c.decodeIfPresent(Int.self, forKey: .protocolVersion) ?? CueProtocol.version
        engine = try c.decodeIfPresent(String.self, forKey: .engine) ?? "heuristic"
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        llm = try c.decodeIfPresent(Bool.self, forKey: .llm) ?? false
        vision = try c.decodeIfPresent(Bool.self, forKey: .vision) ?? false
        voice = try c.decodeIfPresent(Bool.self, forKey: .voice) ?? true
        integrations = try c.decodeIfPresent(String.self, forKey: .integrations) ?? "stub"
        integrationConnect = try c.decodeIfPresent(Bool.self, forKey: .integrationConnect) ?? false
        memory = try c.decodeIfPresent(String.self, forKey: .memory) ?? "local"
        authRequired = try c.decodeIfPresent(Bool.self, forKey: .authRequired) ?? false
    }
}

// MARK: - Local capture handoff

/// What the share extension (or the Shortcuts capture intent) leaves behind for
/// the keyboard. The keyboard extension cannot screenshot — iOS gives keyboard
/// extensions no way to capture the host screen — so the image is read outside
/// and only this small, already-redacted record crosses the App Group boundary.
struct ScreenCapture: Codable, Sendable {
    var appHint: String?
    var text: String
    var redactions: [String]
    var engine: String
    var createdAt: Date
    /// Pre-drafted replies generated inside the main Cue app (for example via
    /// the downloaded MLX model during a Back Tap capture), because iOS
    /// keyboard extensions cannot hold MLX weights within their ~40 MB RAM cap.
    var variants: [Variant]?
    /// The tone used to pre-draft `variants`, so the keyboard can tell if the
    /// user switched tones afterward.
    var draftedStyle: Style?
    /// The text the phone read from the screenshot, kept to spot a second
    /// capture of the same screen.
    var ocr: String?
    /// Replies the service wrote in the same request as the read, in `draftedStyle`.
    var drafted: DraftResponse?

    init(
        appHint: String?,
        text: String,
        redactions: [String],
        engine: String,
        createdAt: Date = Date(),
        variants: [Variant]? = nil,
        draftedStyle: Style? = nil,
        ocr: String? = nil
    ) {
        self.appHint = appHint
        self.text = text
        self.redactions = redactions
        self.engine = engine
        self.createdAt = createdAt
        self.variants = variants
        self.draftedStyle = draftedStyle
        self.ocr = ocr
    }

    /// The keyboard skips a capture older than this. A stale screenshot produces
    /// replies to a conversation the user has already moved on from.
    var isFresh: Bool { Date().timeIntervalSince(createdAt) < 120 }
}
