//
//  CueAppModel.swift
//  Cue
//
//  The app's half of the shared state.
//
//  The keyboard extension is the product; this app exists to get the keyboard
//  switched on, to point it at a server, and to prove the server is alive. It
//  writes to the same App Group the keyboard reads, so a change here is live in
//  the keyboard the next time it appears — no relaunch, no sync.
//

import Foundation
import UIKit
import Speech
import AVFAudio

@MainActor
final class CueAppModel: ObservableObject {

    enum Connection {
        case unknown
        case checking
        case online
        case offline(String)
    }

    /// `AppleKeyboards` is an undocumented-but-stable read-only hint. If the key
    /// is missing we say "unknown" rather than claiming the keyboard is off,
    /// because being told to enable something that is already enabled is worse
    /// than being told nothing.
    enum KeyboardStatus {
        case enabled
        case missing
        case unknown
    }

    let store: CueStore
    let localModels = LocalModelStore()
    private let client: CueClient
    private let mlxDrafter = MLXLocalDrafter.shared

    @Published var serverURLString: String
    @Published var style: Style
    @Published var apiKey: String
    @Published var userName: String
    @Published private(set) var microphoneAuthorized = false
    @Published var appHint: String
    @Published var proactiveEnabled: Bool
    @Published var speakReplies: Bool
    @Published var engine: CueEngine
    @Published var localModelID: String

    /// Whether the user has granted Speech Recognition permission. The keyboard
    /// extension cannot prompt for this itself, so the app shows the status and
    /// a button that opens system Settings.
    @Published private(set) var speechRecognitionAuthorized: Bool = false

    @Published private(set) var connection: Connection = .unknown
    /// Whether Speak works right now, with the first thing to fix. Nil until the first check.
    @Published private(set) var status: CueStatus?
    @Published private(set) var capabilities: Capabilities?
    @Published private(set) var capture: ScreenCapture?
    @Published private(set) var suggestions: [Suggestion] = []
    @Published private(set) var preview: [Variant] = []
    @Published private(set) var previewBusy = false

    /// Which engine wrote `preview`, so the UI can say so plainly. `nil` while
    /// there is nothing to label. `"on-device"` or `"server"` once drafts exist.
    @Published private(set) var previewEngine: String?

    /// The tone the last preview (or the sample) would draft in. Shown so a tone
    /// saved for a contact is visibly in effect rather than a hidden setting.
    @Published private(set) var previewStyle: Style = .auto

    /// True when `previewStyle` came from a saved contact tone rather than the
    /// global picker.
    @Published private(set) var previewStyleFromContact = false

    @Published private(set) var message: String?

    /// What the server remembers about the user and the people they talk to.
    @Published private(set) var facts: [MemoryHit] = []
    @Published private(set) var memoryNote: String?
    @Published private(set) var connectNote: String?
    @Published private(set) var connectedApps: Set<String> = []

    /// Deliberately a made-up thread, not the user's. It exercises the same
    /// `/draft` call the keyboard makes so "did I set this up right?" has an
    /// answer before the user is typing to a real person.
    private static let sampleScreen = """
        Priya: Are we still on for Thursday at 3?
        Priya: I can push it to Friday morning if that helps.
        """

    init(store: CueStore = .shared, client: CueClient = .shared) {
        self.store = store
        self.client = client
        self.serverURLString = store.serverURLString
        self.style = store.style
        self.apiKey = store.apiKey
        self.userName = store.userName ?? ""
        self.appHint = store.appHint
        self.proactiveEnabled = store.proactiveEnabled
        self.speakReplies = store.speakReplies
        self.engine = store.engine
        let savedModel = store.localModelID
        self.localModelID = savedModel.isEmpty ? LocalModelCatalog.recommended.id : savedModel
        self.capture = store.loadCapture()
        refreshSpeechStatus()
    }

    // MARK: - Lifecycle

    func start() async {
        capture = store.loadCapture()
        localModels.refreshStates()
        refreshSpeechStatus()
        await checkServer()
        await refreshConnections()
    }

    func refreshOnForeground() {
        capture = store.loadCapture()
        localModels.refreshStates()
        Task {
            await refreshConnections()
            await refreshStatus()
            if proactiveEnabled { await loadSuggestions() }
        }
    }

    // MARK: - Settings

    /// Called on submit and when leaving Settings. Each setter posts the Darwin
    /// notification the keyboard listens for.
    func persist() {
        store.serverURLString = serverURLString
        store.style = style
        store.apiKey = apiKey
        store.appHint = appHint
        store.proactiveEnabled = proactiveEnabled
        store.speakReplies = speakReplies
        store.engine = engine
        store.localModelID = localModelID
    }

    /// Re-reads Speech Recognition authorization from the system. Called on init
    /// and whenever the app becomes active, so the status line in Settings is
    /// honest rather than cached.
    func refreshSpeechStatus() {
        speechRecognitionAuthorized = SFSpeechRecognizer.authorizationStatus() == .authorized
        microphoneAuthorized = AVAudioApplication.shared.recordPermission == .granted
    }

    /// True when iOS will still show its own prompt. After one refusal iOS
    /// never asks again, and the only way forward is the Settings app.
    var canAskForVoice: Bool {
        AVAudioApplication.shared.recordPermission == .undetermined
            || SFSpeechRecognizer.authorizationStatus() == .notDetermined
    }

    /// Asks for the microphone, then speech recognition. The keyboard cannot
    /// show either prompt, so the app asks for both.
    func requestVoicePermissions() {
        Task {
            _ = await AVAudioApplication.requestRecordPermission()
            requestSpeechAuthorization()
        }
    }

    /// The user's own name, so a reply is written as them and to the other person.
    func saveUserName() {
        let name = userName.trimmingCharacters(in: .whitespacesAndNewlines)
        store.userName = name.isEmpty ? nil : name
    }

    /// Prompts the system for Speech Recognition permission. This is what makes
    /// Cue appear in Settings > Privacy & Security > Speech Recognition — iOS
    /// only lists an app there once it has asked for authorization. The keyboard
    /// extension itself cannot request this permission, so the app must do it.
    func requestSpeechAuthorization() {
        SFSpeechRecognizer.requestAuthorization { status in
            Task { @MainActor in
                self.refreshSpeechStatus()
                await self.refreshStatus()
            }
        }
    }

    /// Opens the system Settings app so the user can grant Full Access, the
    /// keyboard, microphone, or Speech Recognition permission. The keyboard
    /// extension itself cannot open Settings, so this is the app's one job.
    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: - Local MLX models

    var activeLocalModel: LocalModel? {
        LocalModelCatalog.model(withID: localModelID)
    }

    var isLocalModelConnected: Bool {
        engine == .localModel && localModels.state(for: localModelID).isReady
    }

    func selectEngine(_ next: CueEngine) {
        engine = next
        persist()
        if next == .server {
            Task { await checkServer() }
        } else {
            message = nil
        }
    }

    func selectLocalModel(_ model: LocalModel) {
        localModelID = model.id
        engine = .localModel
        persist()
        message = "Connected to \(model.name). Replies run locally with no server."
    }

    func downloadLocalModel(_ model: LocalModel) {
        message = nil
        localModels.download(model) { [weak self] in
            self?.selectLocalModel(model)
        }
    }

    func cancelLocalModelDownload(_ model: LocalModel) {
        localModels.cancelDownload(for: model.id)
    }

    func deleteLocalModel(_ model: LocalModel) {
        let wasActive = (localModelID == model.id)
        localModels.delete(model.id)
        if wasActive {
            Task { await mlxDrafter.unload() }
            if let fallback = LocalModelCatalog.all.first(where: { localModels.state(for: $0.id).isReady }) {
                localModelID = fallback.id
                persist()
                message = "Removed \(model.name). Connected to \(fallback.name)."
            } else {
                message = "Removed \(model.name). Download a local model to draft offline."
            }
        }
    }

    var keyboardStatus: KeyboardStatus {
        guard let list = UserDefaults.standard.array(forKey: "AppleKeyboards") as? [String],
              !list.isEmpty else { return .unknown }
        let identifier = (Bundle.main.bundleIdentifier ?? "com.viktron.cadence") + ".keyboard"
        return list.contains { $0.caseInsensitiveCompare(identifier) == .orderedSame } ? .enabled : .missing
    }

    var serverURLIsValid: Bool {
        store.baseURL != nil || URL(string: serverURLString)?.host != nil
    }

    // MARK: - Server

    func checkServer() async {
        persist()
        guard let url = URL(string: serverURLString), url.scheme != nil, url.host != nil else {
            connection = .offline("That is not a URL. Try http://localhost:8000")
            capabilities = nil
            return
        }
        connection = .checking
        message = nil
        do {
            let caps = try await client.capabilities()
            // /capabilities needs no key, so a wrong key passes it. /health checks the key.
            _ = try await client.health()
            capabilities = caps
            connection = .online
            if proactiveEnabled { await loadSuggestions() }
        } catch {
            capabilities = nil
            connection = .offline(Self.readable(error))
        }
        await refreshStatus()
    }

    /// Runs every check Speak depends on and publishes the result for Home.
    func refreshStatus() async {
        refreshSpeechStatus()
        let server = await CueHealth.serverCheck(client: client, hasAddress: store.baseURL != nil)
        let enabled: Bool?
        switch keyboardStatus {
        case .enabled: enabled = true
        case .missing: enabled = false
        case .unknown: enabled = nil
        }
        status = CueStatus.evaluate(
            keyboard: CueHealth.keyboardCheck(enabled: enabled),
            fullAccess: CueHealth.fullAccessCheck(granted: store.keyboardFullAccess),
            microphone: CueHealth.microphoneCheck(),
            speech: CueHealth.speechCheck(),
            server: server,
            phone: CueHealth.phoneCheck()
        )
    }

    // MARK: - Memory and connections

    func loadMemory() async {
        do {
            facts = try await client.memory(userID: store.userID).facts
            memoryNote = nil
        } catch {
            facts = []
            memoryNote = Self.readable(error)
        }
    }

    func remember(_ text: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        do {
            facts = try await client.addMemory(MemoryAddRequest(userID: store.userID, text: text)).facts
            memoryNote = nil
        } catch {
            memoryNote = Self.readable(error)
        }
    }

    func forget(_ fact: MemoryHit) async {
        do {
            facts = try await client.forgetMemory(MemoryAddRequest(userID: store.userID, text: fact.text)).facts
            memoryNote = nil
        } catch {
            memoryNote = Self.readable(error)
        }
    }

    func disconnect(_ toolkit: String) async {
        do {
            let response = try await client.disconnect(userID: store.userID, toolkit: toolkit)
            if response.error.isEmpty {
                connectedApps = Set(response.connected)
                connectNote = nil
                if proactiveEnabled { await loadSuggestions() }
            } else {
                connectNote = response.error
            }
        } catch {
            connectNote = Self.readable(error)
        }
    }

    /// Returns the sign-in page for one app, or sets `connectNote` to the reason
    /// there is none.
    func connectURL(for toolkit: String) async -> URL? {
        persist()
        do {
            let response = try await client.connect(userID: store.userID, toolkit: toolkit)
            connectNote = response.error.isEmpty ? nil : response.error
            return response.url.flatMap(URL.init(string:))
        } catch {
            connectNote = Self.readable(error)
            return nil
        }
    }

    /// Reads which apps finished signing in. Runs on foreground and while the
    /// user waits for a sign-in page to finish.
    func refreshConnections() async {
        do {
            let response = try await client.connections(userID: store.userID)
            if response.error.isEmpty {
                connectedApps = Set(response.connected)
                connectNote = nil
            } else {
                connectNote = response.error
            }
        } catch {
            connectNote = Self.readable(error)
        }
    }

    /// Polls after the sign-in page opens, until the app shows as connected or
    /// about a minute passes.
    func waitForConnection(_ toolkit: String) async {
        for _ in 0..<12 {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            await refreshConnections()
            if connectedApps.contains(toolkit) {
                if proactiveEnabled { await loadSuggestions() }
                return
            }
        }
    }

    func loadSuggestions() async {
        persist()
        var request = ProactiveRequest()
        request.userID = store.userID
        request.appHint = appHint.isEmpty ? nil : appHint
        request.limit = 6
        do {
            suggestions = try await client.proactive(request).suggestions
        } catch {
            // Suggestions are a bonus, never the point. A failure here must not
            // paint the whole app as broken.
            suggestions = []
        }
    }

    // MARK: - Capture

    func reloadCapture() {
        capture = store.loadCapture()
        preview = []
        previewEngine = nil
        message = nil
    }

    func clearCapture() {
        store.clearCapture()
        capture = nil
        preview = []
        previewEngine = nil
        suggestions = []
        message = "Cleared. The keyboard will wait for the next Back Tap."
    }

    // MARK: - Preview

    func previewReplies() async {
        persist()
        previewBusy = true
        message = nil
        previewEngine = nil
        defer { previewBusy = false }

        var request = DraftRequest()
        request.userID = store.userID
        request.userName = store.userName
        // Same rule the keyboard follows: a tone saved for the person on screen
        // beats the global picker. The sample thread names Priya, so setting a
        // tone for her is directly visible here.
        let tone = store.resolvedStyle(for: capture?.text ?? Self.sampleScreen, fallback: style)
        previewStyle = tone
        previewStyleFromContact = tone != style
        request.style = tone
        request.appHint = appHint.isEmpty ? nil : appHint
        request.screenText = Self.sampleScreen
        request.variants = 3

        // Honor the selected engine strictly so local drafting never silently
        // reaches out to a server.
        switch engine {
        case .localModel:
            let chosen = LocalModelCatalog.model(withID: localModelID) ?? LocalModelCatalog.recommended
            guard localModels.state(for: chosen.id).isReady else {
                message = "\(chosen.name) is not downloaded yet. Tap Download in Local models first."
                return
            }
            do {
                let result = try await mlxDrafter.draft(
                    request,
                    model: chosen,
                    directory: localModels.localDirectory(for: chosen.id),
                    hub: localModels.hub
                )
                preview = result.variants
                previewEngine = "mlx:\(result.engine)"
                message = "Drafted locally with \(result.engine) — \(result.variants.count) replies, no server used."
            } catch {
                message = Self.readable(error)
            }

        case .apple:
            switch await OnDeviceDrafter.draft(request) {
            case .drafted(let onDeviceVariants, let engineName):
                preview = onDeviceVariants
                previewEngine = engineName
                message = "Drafted \(engineName) — \(onDeviceVariants.count) replies, no server needed."
            case .unavailable(let reason):
                NSLog("[Cadence] on-device preview unavailable: %@", reason)
                message = "Apple Intelligence isn't available (\(reason)). Switch to Downloaded model above to run locally."
            }

        case .server:
            do {
                let response = try await client.draft(request)
                preview = response.variants
                if response.variants.isEmpty {
                    previewEngine = nil
                    message = "The server answered but had no drafts. Check the server log."
                } else {
                    previewEngine = "server"
                    message = "Drafted by the server."
                }
            } catch {
                message = Self.readable(error)
            }
        }
    }

    func copy(_ text: String) {
        UIPasteboard.general.string = text
        message = "Copied. Paste it anywhere."
    }

    // MARK: - Helpers

    private static func readable(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            return description
        }
        return error.localizedDescription
    }
}
