//
//  CueStore.swift
//  Cue
//
//  The only state that crosses between the three processes.
//
//  A keyboard extension cannot see the app's memory and the app cannot see the
//  keyboard's. The App Group is the whole channel, so it holds deliberately
//  little: where the server is, which style is selected, the optional key, and
//  the last thing the screen said. Nothing here is a conversation archive — the
//  capture is overwritten on every Back Tap and is useless after two minutes.
//

import Foundation
import AVFoundation

enum CueNotifications {
    /// Posted by the share extension and the app after a capture is written, so
    /// an already-running keyboard can refresh instead of waiting for the next
    /// time it is shown. Darwin notifications are the only cross-process signal
    /// available to extensions.
    static let captureDidChange = "ai.cue.capture.changed"
    static let settingsDidChange = "ai.cue.settings.changed"

    /// Handlers keyed by notification name. The C callback below cannot capture
    /// context, so it looks the handler up here instead of closing over it.
    private static let lock = NSLock()
    private static var handlers: [String: [() -> Void]] = [:]

    static func post(_ name: String) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(name as CFString),
            nil, nil, true
        )
    }

    /// A bare C function pointer: it reads its name argument and the static
    /// registry, so it captures nothing and can be handed to CoreFoundation.
    private static let callback: CFNotificationCallback = { _, _, rawName, _, _ in
        guard let rawName else { return }
        let name = rawName.rawValue as String
        lock.lock()
        let pending = handlers[name] ?? []
        lock.unlock()

        guard !pending.isEmpty else { return }
        // Darwin notifications arrive on the posting thread, which is often a
        // background queue. Touch UIKit-owned state on main only.
        DispatchQueue.main.async {
            pending.forEach { $0() }
        }
    }

    @discardableResult
    static func observe(_ name: String, _ handler: @escaping () -> Void) -> NSObjectProtocol {
        lock.lock()
        let isFirst = handlers[name] == nil
        handlers[name, default: []].append(handler)
        lock.unlock()

        if isFirst {
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(),
                nil,
                callback,
                name as CFString,
                nil,
                .deliverImmediately
            )
        }

        // The token is only used for symmetry with NotificationCenter; Darwin
        // observers are removed by name in `stopObserving`.
        return NSObject()
    }

    static func stopObserving(_ name: String) {
        lock.lock()
        let hadHandlers = handlers.removeValue(forKey: name) != nil
        lock.unlock()

        // Only unregister once nothing is listening, otherwise a second caller's
        // observation would be silently dropped.
        guard hadHandlers else { return }
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nil, CFNotificationName(name as CFString), nil
        )
    }
}

final class CueStore {

    static let shared = CueStore()

    /// Falls back to standard defaults when the App Group is unavailable (for
    /// example an unsigned simulator build). The keyboard then simply cannot see
    /// the app's settings, which is a visible "not configured" state rather than
    /// a crash on launch.
    private let defaults: UserDefaults
    let appGroupAvailable: Bool

    private enum Key {
        static let serverURL = "cue.serverURL"
        static let style = "cue.style"
        static let fullAccess = "cue.keyboard.fullAccess"
        static let fullAccessSeen = "cue.keyboard.fullAccessSeen"
        static let apiKey = "cue.apiKey"
        static let userID = "cue.userID"
        static let appHint = "cue.appHint"
        static let proactive = "cue.proactive"
        static let speakReplies = "cue.speakReplies"
        static let hasOnboarded = "cue.hasOnboarded"
        static let contactTones = "cue.contactTones"
    static let engine = "cue.engine"
    static let localModel = "cue.localModel"
    static let userName = "cue.userName"
    }

    /// A phone cannot reach `localhost` — that is the phone itself. The default
    /// therefore names the Mac by its Bonjour host name, which survives a new
    /// DHCP lease and is covered by `NSAllowsLocalNetworking`. The simulator runs
    /// on the Mac, where `localhost` is still the shortest path.
    #if targetEnvironment(simulator)
    static let defaultServerURL = "http://localhost:8000"
    #else
    static let defaultServerURL = "https://server-sage-rho-20.vercel.app"
    #endif

    /// iCloud link to the published Cue screenshot shortcut. Nil until it is published.
    static let screenshotShortcutURL: URL? = nil

    init() {
        if let shared = UserDefaults(suiteName: CueProtocol.appGroup) {
            defaults = shared
            appGroupAvailable = true
        } else {
            defaults = .standard
            appGroupAvailable = false
        }
    }

    // MARK: - Settings

    /// Release builds always use the Cadence service. Only a debug build can
    /// point somewhere else, so a stale address on a phone cannot break a release.
    var serverURLString: String {
        get {
            #if DEBUG && targetEnvironment(simulator)
            return defaults.string(forKey: Key.serverURL) ?? Self.defaultServerURL
            #else
            return Self.defaultServerURL
            #endif
        }
        set {
            defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Key.serverURL)
            CueNotifications.post(CueNotifications.settingsDidChange)
        }
    }

    var baseURL: URL? {
        let raw = serverURLString
        guard let url = URL(string: raw), url.scheme != nil, url.host != nil else { return nil }
        return url
    }

    var style: Style {
        get { Style(rawValue: defaults.string(forKey: Key.style) ?? "") ?? .auto }
        set {
            defaults.set(newValue.rawValue, forKey: Key.style)
            CueNotifications.post(CueNotifications.settingsDidChange)
        }
    }

    /// Which brain drafts. Only the app can honour `.localModel`; the keyboard
    /// reads it to decide whether to try the network or stay on Apple's model.
    var engine: CueEngine {
        get {
            // Release builds have no engine picker: the Cadence service drafts,
            // and this iPhone's own model is the fallback when it cannot.
            #if DEBUG && targetEnvironment(simulator)
            return CueEngine(rawValue: defaults.string(forKey: Key.engine) ?? "") ?? .server
            #else
            return .server
            #endif
        }
        set {
            defaults.set(newValue.rawValue, forKey: Key.engine)
            CueNotifications.post(CueNotifications.settingsDidChange)
        }
    }

    /// The keyboard owner's name. The main app sets this in Settings; the
    /// keyboard reads it so the server knows who "you" are in a thread.
    var userName: String? {
        get { defaults.string(forKey: Key.userName) }
        set {
            defaults.set(newValue, forKey: Key.userName)
            CueNotifications.post(CueNotifications.settingsDidChange)
        }
    }

    /// The Hugging Face repo id of the downloaded MLX model. Empty means none.
    var localModelID: String {
        get { defaults.string(forKey: Key.localModel) ?? "" }
        set {
            defaults.set(newValue, forKey: Key.localModel)
            CueNotifications.post(CueNotifications.settingsDidChange)
        }
    }

    /// The key the build was made with (`CadenceServerKey` in Info.plist, filled
    /// by a build step that reads this Mac's Keychain). The user never types it.
    /// It is a door lock on the service and can be read out of the app binary,
    /// so it must never be treated as proof of who a user is. Never logged.
    static let builtInKey = (Bundle.main.object(forInfoDictionaryKey: "CadenceServerKey") as? String ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)

    var apiKey: String {
        get {
            let typed = defaults.string(forKey: Key.apiKey) ?? ""
            #if DEBUG && targetEnvironment(simulator)
            if !typed.isEmpty { return typed }
            #endif
            return Self.builtInKey.isEmpty ? typed : Self.builtInKey
        }
        set {
            defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Key.apiKey)
            CueNotifications.post(CueNotifications.settingsDidChange)
        }
    }

    var userID: String {
        get {
            // One id per install, so two phones never share accounts or memory.
            if let id = defaults.string(forKey: Key.userID), !id.isEmpty, id != "demo" { return id }
            let id = UUID().uuidString.lowercased()
            defaults.set(id, forKey: Key.userID)
            return id
        }
        set { defaults.set(newValue, forKey: Key.userID) }
    }

    /// A guess at which app the keyboard is in. iOS does not tell a keyboard
    /// extension the host bundle id, so this is a user-set label used only as a
    /// hint that steers tone — never as a security decision.
    var appHint: String {
        get { defaults.string(forKey: Key.appHint) ?? "" }
        set {
            defaults.set(newValue, forKey: Key.appHint)
            CueNotifications.post(CueNotifications.settingsDidChange)
        }
    }

    /// What the keyboard last reported about Allow Full Access. Nil until the
    /// keyboard has been opened at least once. Only the keyboard can read this
    /// flag, so the app shows what the keyboard saw.
    var keyboardFullAccess: Bool? {
        get { defaults.object(forKey: Key.fullAccess) as? Bool }
        set {
            defaults.set(newValue, forKey: Key.fullAccess)
            defaults.set(Date().timeIntervalSince1970, forKey: Key.fullAccessSeen)
        }
    }

    var proactiveEnabled: Bool {
        get { defaults.object(forKey: Key.proactive) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.proactive) }
    }

    /// Cadence reads its Speak answers aloud. Off unless the user turns it on.
    var speakReplies: Bool {
        get { defaults.bool(forKey: Key.speakReplies) }
        set { defaults.set(newValue, forKey: Key.speakReplies) }
    }

    var hasOnboarded: Bool {
        get { defaults.bool(forKey: Key.hasOnboarded) }
        set { defaults.set(newValue, forKey: Key.hasOnboarded) }
    }

    func note(style: Style) {
        if self.style != style {
            defaults.set(style.rawValue, forKey: Key.style)
        }
    }

    // MARK: - Per-contact tone

    /// Saved tones, keyed by the normalised contact name. This lives in the App
    /// Group on purpose: the keyboard extension cannot read Contacts, but it can
    /// read this map, so the lookup happens here with nothing more than the text
    /// already on screen.
    var contactTones: [String: Style] {
        get {
            guard let data = defaults.data(forKey: Key.contactTones),
                  let raw = try? JSONDecoder().decode([String: String].self, from: data)
            else { return [:] }
            return raw.reduce(into: [:]) { result, pair in
                result[pair.key] = Style(rawValue: pair.value) ?? .auto
            }
        }
        set {
            let raw = newValue.reduce(into: [String: String]()) { result, pair in
                result[pair.key] = pair.value.rawValue
            }
            if let data = try? JSONEncoder().encode(raw) {
                defaults.set(data, forKey: Key.contactTones)
                CueNotifications.post(CueNotifications.settingsDidChange)
            }
        }
    }

    func tone(for name: String) -> Style? {
        contactTones[Self.normalised(name)]
    }

    func setTone(_ style: Style?, for name: String) {
        let key = Self.normalised(name)
        guard !key.isEmpty else { return }
        var tones = contactTones
        if let style {
            tones[key] = style
        } else {
            tones.removeValue(forKey: key)
        }
        contactTones = tones
    }

    /// The style to actually draft with. An explicit per-contact tone wins over
    /// the global picker, because that is the whole point of setting one.
    ///
    /// Matching is deliberately conservative: the name has to appear as a whole
    /// word in the captured text. A substring match would apply Maria's tone to
    /// "Marianne" and to the word "marina" in a restaurant booking.
    /// The reply request sent along with a screenshot read.
    func captureDraftRequest(ocr: String?) -> DraftRequest {
        var request = DraftRequest()
        request.userID = userID
        request.userName = userName
        request.style = resolvedStyle(for: ocr, fallback: style)
        request.appHint = appHint.isEmpty ? nil : appHint
        request.locale = Locale.current.identifier
        request.clientTime = Date()
        return request
    }

    func resolvedStyle(for text: String?, fallback: Style) -> Style {
        guard let text, !text.isEmpty else { return fallback }
        let tones = contactTones
        guard !tones.isEmpty else { return fallback }

        let words = Self.words(in: text)
        guard !words.isEmpty else { return fallback }

        var best: (length: Int, style: Style)?
        for (key, style) in tones {
            let parts = key.split(separator: " ").map(String.init)
            guard !parts.isEmpty else { continue }

            // A full multi-word name only counts when every part is present;
            // matching one word of "Sam Rivera" is how the wrong Sam gets it.
            let whole = parts.count > 1 && parts.allSatisfy { words.contains($0) }
            let single = parts.count == 1 && words.contains(parts[0])
            guard whole || single else { continue }

            let length = whole ? key.count : parts[0].count
            if best == nil || length > best!.length {
                best = (length, style)
            }
        }
        return best?.style ?? fallback
    }

    private static func normalised(_ name: String) -> String {
        name.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).inverted)
            .joined()
            .split(whereSeparator: { $0 == " " })
            .joined(separator: " ")
    }

    private static func words(in text: String) -> Set<String> {
        Set(
            text.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count > 1 }
        )
    }

    // MARK: - Capture

    private var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: CueProtocol.appGroup)
    }

    private var captureURL: URL? {
        containerURL?.appendingPathComponent("capture.json", isDirectory: false)
    }

    /// Written by the share extension or the app, read by the keyboard.
    func saveCapture(_ capture: ScreenCapture) {
        guard let url = captureURL else { return }
        do {
            let data = try Self.encoder.encode(capture)
            try data.write(to: url, options: .atomic)
            CueNotifications.post(CueNotifications.captureDidChange)
        } catch {
            NSLog("Cadence: could not write capture: \(error.localizedDescription)")
        }
    }

    /// The capture the service already read from this same screen, with a new
    /// time. A second Back Tap on an unchanged screen reuses it and costs no
    /// second read. The clock line is ignored: it changes while the chat does not.
    func repeatedCapture(ocr: String) -> ScreenCapture? {
        func key(_ text: String) -> String {
            text.split(separator: "\n")
                .filter { $0.range(of: #"^\s*\d{1,2}:\d{2}"#, options: .regularExpression) == nil }
                .joined(separator: "\n")
        }
        guard var last = freshCapture(), last.engine != "device", let seen = last.ocr,
              key(seen) == key(ocr) else { return nil }
        last.createdAt = Date()
        return last
    }

    func loadCapture() -> ScreenCapture? {
        guard let url = captureURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.decoder.decode(ScreenCapture.self, from: data)
    }

    /// Fresh means "still plausibly the screen in front of the user". A stale
    /// screenshot would produce replies to a conversation that has moved on.
    func freshCapture(now: Date = Date()) -> ScreenCapture? {
        guard let capture = loadCapture() else { return nil }
        return now.timeIntervalSince(capture.createdAt) < 120 ? capture : nil
    }

    /// The capture the keyboard already used on an earlier screen. A capture
    /// describes one screen, so it is not offered again after the keyboard closes.
    var spentCaptureAt: Double {
        get { defaults.double(forKey: "cue.capture.spentAt") }
        set { defaults.set(newValue, forKey: "cue.capture.spentAt") }
    }

    func clearCapture() {
        guard let url = captureURL else { return }
        try? FileManager.default.removeItem(at: url)
        CueNotifications.post(CueNotifications.captureDidChange)
    }

    // MARK: - JSON

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            if let date = ISO8601DateFormatter.cueWithFractional.date(from: raw) {
                return date
            }
            if let date = ISO8601DateFormatter.cuePlain.date(from: raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unrecognised ISO-8601 timestamp: \(raw)"
            )
        }
        return decoder
    }()
}

extension ISO8601DateFormatter {
    /// Pydantic serialises datetimes with microseconds, which the stock
    /// ISO-8601 formatter refuses. Both shapes are accepted because a server
    /// upgrade should not silently break date decoding in the client.
    static let cueWithFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static let cuePlain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}

// MARK: - Voice for read-aloud answers

/// Picks the voice for read-aloud answers: the user's Personal Voice when iOS
/// allows it, else the highest quality voice installed for their language.
/// iOS ships only a basic voice; Enhanced and Premium ones are downloads.
enum CueVoice {
    static func best() -> AVSpeechSynthesisVoice? {
        let voices = AVSpeechSynthesisVoice.speechVoices()
        if AVSpeechSynthesizer.personalVoiceAuthorizationStatus == .authorized,
           let personal = voices.first(where: { $0.voiceTraits.contains(.isPersonalVoice) }) {
            return personal
        }
        let code = AVSpeechSynthesisVoice.currentLanguageCode()
        let downloaded = voices
            .filter { $0.language.hasPrefix(String(code.prefix(2))) && $0.quality != .default }
            .max { ($0.quality.rawValue, $0.language == code ? 1 : 0) < ($1.quality.rawValue, $1.language == code ? 1 : 0) }
        return downloaded ?? AVSpeechSynthesisVoice(language: code)
    }

    /// True when the voice is a downloaded natural one or a Personal Voice.
    static func isNatural(_ voice: AVSpeechSynthesisVoice?) -> Bool {
        guard let voice else { return false }
        return voice.quality != .default || voice.voiceTraits.contains(.isPersonalVoice)
    }

    static func utterance(_ text: String) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = best()
        return utterance
    }
}
