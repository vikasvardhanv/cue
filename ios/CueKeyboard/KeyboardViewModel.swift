//
//  KeyboardViewModel.swift
//  CueKeyboard
//
//  Everything the keyboard knows, in one observable object.
//
//  The view controller owns exactly two things the model cannot: the
//  `textDocumentProxy` and the web view that carries audio. Both reach the model
//  as closures. That keeps this file free of UIKit and, more importantly, means
//  there is one place where text is inserted — so there is one place to audit
//  for "did the keyboard ever type something the user did not choose".
//
//  State is deliberately three-valued rather than one `isLoading` flag: an empty
//  bar, a spinner and an error look identical to a user staring at a keyboard,
//  and the difference between "no capture yet" and "server refused" is the
//  difference between waiting and fixing something.
//

import Foundation
import SwiftUI
import UIKit
import AVFoundation

@MainActor
final class KeyboardViewModel: ObservableObject {

    enum Phase: Equatable {
        /// Nothing captured yet, or the capture is older than the freshness
        /// window. The bar explains how to get one rather than showing an error.
        case idle
        case loading
        case ready
        case failed(String)
    }

    // MARK: - Published state

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var variants: [Variant] = []
    @Published private(set) var capture: ScreenCapture?
    @Published private(set) var suggestedAction: SuggestedAction = SuggestedAction()
    @Published private(set) var understanding: Understanding = .empty
    @Published private(set) var style: Style = .auto

    @Published private(set) var isListening = false
    @Published private(set) var level: Float = 0
    @Published private(set) var liveTranscript = ""

    /// The last text auto-inserted into the field, shown in the input bar so the
    /// user sees what landed without having to tap a chip.
    @Published private(set) var insertedText = ""

    /// Set when an action needs a second tap. The sheet reads this; dismissing it
    /// must leave the keyboard untouched.
    @Published var pendingAction: SuggestedAction?
    @Published private(set) var banner: String?
    /// Whether Speak works, read on each open. Drives the light on Speak.
    @Published private(set) var status: CueStatus?
    /// Why the last Speak did not give a reply. Stays on the top bar until the next Speak.
    @Published private(set) var problem: String?

    /// True while the Speak key owns the mic: what is said goes to the agent
    /// as an instruction instead of into the text field.
    @Published var agentMode = false
    /// The full answer is shown over the keys.
    @Published var showingAnswer = false
    @Published private(set) var agentBusy = false
    /// The app the server recognised from the last capture, shown in the bar.
    @Published private(set) var detectedApp: String?
    /// One line about the current screen, shown in the top bar.
    @Published private(set) var insight: String?

    @Published var shiftActive = false
    @Published var showingNumbers = false

    // MARK: - Wiring supplied by the controller

    var insertText: ((String) -> Void)?
    var deleteBackward: (() -> Void)?
    var hasTextBeforeCursor: (() -> Bool)?
    var documentContext: (() -> String?)?
    /// Trait of the focused field ("email", "url", "search", "send"). The only
    /// thing iOS lets a keyboard know about where it is typing.
    var fieldHint: (() -> String?)?
    var returnKeyLabel: (() -> String)?
    var nextKeyboard: (() -> Void)?
    var needsInputModeSwitch: (() -> Bool)?

    // MARK: - Private

    private let store: CueStore
    private let voice = AVSpeechSynthesizer()
    private let client: CueClient
    private var draftTask: Task<Void, Never>?
    private var bannerTask: Task<Void, Never>?
    private var statusCheckedAt: Date?

    /// Set once per draft cycle so the best variant is written straight into the
    /// text field the first time drafts land, without the user having to tap a
    /// chip. Resets on every new draft request so each fresh capture re-inserts.
    private var hasAutoInserted = false

    /// A capture is only worth drafting from if it has actual words in it. OCR of
    /// a blank screen returns an empty string, and asking the server to draft
    /// from nothing produces three generic replies — which is worse than the
    /// honest "take a screenshot first" state.
    private var usableCaptureText: String? {
        guard let capture, capture.isFresh else { return nil }
        let trimmed = capture.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count >= 8 ? trimmed : nil
    }

    private var reminderAskedAt: Date?
    /// The last server answer and the screen it was written for. The same
    /// screen read again gets the same replies without a second request.
    private var drafted: (key: String, response: DraftResponse)?
    /// What iOS said about Full Access when the keyboard last appeared.
    private var liveFullAccess: Bool?
    /// The request now on its way, so the same one is not sent twice.
    private var pendingKey: String?
    /// What the user said to Speak in the last two minutes. A pause ends the
    /// recording, not the thought: the next words continue these.
    private var spoken: [String] = []
    private var spokenAt: Date?
    private var reminder: String?

    init(store: CueStore = .shared, client: CueClient = .shared) {
        self.store = store
        self.client = client
        style = store.style
    }

    // MARK: - Lifecycle

    /// Called every time the keyboard appears. Cheap, synchronous, and it never
    /// hits the network: the bar must be painted before the host app finishes
    /// its transition or the keyboard looks like it failed to load.
    func refresh() {
        style = store.style
        Task { [weak self] in await self?.refreshStatus() }
        let latest = store.freshCapture()
        // A capture used on an earlier screen says nothing about this one.
        self.capture = latest?.createdAt.timeIntervalSince1970 == store.spentCaptureAt ? nil : latest

        loadReminder()

        guard usableCaptureText != nil else {
            if phase != .loading {
                phase = .idle
                variants = []
            }
            return
        }
        if phase != .loading {
            phase = .ready
        }
        requestDrafts()
    }

    /// Checks what Speak needs. The server check is a network call, so it runs
    /// at most every 30 seconds. Without Full Access the keyboard cannot reach
    /// the network at all, and the check says so instead of trying.
    func refreshStatus(force: Bool = false) async {
        if !force, let checked = statusCheckedAt, Date().timeIntervalSince(checked) < 30, status != nil {
            return
        }
        statusCheckedAt = Date()
        let fullAccess = liveFullAccess ?? store.keyboardFullAccess
        let server: CueCheck
        if fullAccess == false {
            server = CueCheck(id: "server", title: "Cadence service", light: .down,
                              detail: "Needs Full Access so the keyboard can connect.")
        } else {
            server = await CueHealth.serverCheck(client: client, hasAddress: store.baseURL != nil)
        }
        status = CueStatus.evaluate(
            keyboard: CueHealth.keyboardCheck(enabled: true),
            fullAccess: CueHealth.fullAccessCheck(granted: fullAccess),
            speech: CueHealth.speechCheck(),
            server: server,
            phone: CueHealth.phoneCheck()
        )
    }

    /// Asks the server what the user should know right now (a meeting that
    /// starts soon, an email waiting on them) and shows it in the top bar. Runs
    /// on every keyboard open, in any app. A capture's own insight wins.
    private func loadReminder() {
        guard store.proactiveEnabled, store.baseURL != nil,
              store.engine == .server || !store.apiKey.isEmpty else { return }
        // Once a minute is plenty: the keyboard appears far more often than
        // a calendar or an inbox changes.
        if let asked = reminderAskedAt, Date().timeIntervalSince(asked) < 60 {
            if insight == nil { insight = reminder }
            return
        }
        reminderAskedAt = Date()
        var request = ProactiveRequest()
        request.userID = store.userID
        request.appHint = store.appHint.isEmpty ? nil : store.appHint
        request.limit = 1
        Task { [weak self] in
            guard let self,
                  let tip = try? await self.client.proactive(request).suggestions.first else { return }
            self.reminder = tip.subtitle.isEmpty ? tip.title : "\(tip.title): \(tip.subtitle)"
            if self.insight == nil { self.insight = self.reminder }
        }
    }

    /// Called when the keyboard closes. The user may be going to another chat,
    /// so everything read from this screen is dropped. The next screen needs
    /// its own Back Tap.
    /// Called when the keyboard appears, with what iOS says about Full Access.
    func reportFullAccess(_ granted: Bool) {
        // A status checked before the user turned Full Access on is wrong now.
        if liveFullAccess != granted { statusCheckedAt = nil }
        liveFullAccess = granted
        store.keyboardFullAccess = granted
    }

    func keyboardClosed() {
        draftTask?.cancel()
        if let capture { store.spentCaptureAt = capture.createdAt.timeIntervalSince1970 }
        capture = nil
        variants = []
        insight = nil
        pendingAction = nil
        detectedApp = nil
        showingAnswer = false
        voice.stopSpeaking(at: .immediate)
        // `insertedText` stays: a repeated Back Tap closes and opens the
        // keyboard, and the next draft must replace the old one, not follow it.
        phase = .idle
    }

    /// The capture changed under us — a Back Tap happened while the keyboard was
    /// open. Draft immediately; the user is looking at the new screen.
    func captureDidChange() {
        guard let capture = store.freshCapture() else { return }
        self.capture = capture
        requestDrafts()
    }

    // MARK: - Drafting

    func requestDrafts() {
        guard let screenText = usableCaptureText else {
            phase = .idle
            variants = []
            return
        }

        var request = DraftRequest()
        request.userID = store.userID
        request.userName = store.userName
        // A tone saved for the person on screen wins over the global picker.
        let resolvedStyle = store.resolvedStyle(for: capture?.text, fallback: store.style)
        request.style = resolvedStyle
        request.screenText = screenText
        request.appHint = capture?.appHint ?? (store.appHint.isEmpty ? nil : store.appHint)
        request.fieldHint = fieldHint?()
        request.threadContext = typedByUser()
        request.locale = Locale.current.identifier
        request.clientTime = Date()

        // The same screen in the same tone: a repeated Back Tap, or the keyboard
        // opening again. The replies on hand are still the right ones.
        let key = "\(resolvedStyle.rawValue)|\(screenText)"
        if let drafted, drafted.key == key {
            apply(drafted.response)
            return
        }
        // The service wrote replies while it read the screenshot. They are used
        // only when nothing they did not know about applies: same tone, a plain
        // message field, and no text of the user's own in it.
        if let ready = capture?.drafted, !ready.variants.isEmpty,
           capture?.draftedStyle == resolvedStyle,
           request.threadContext == nil,
           request.fieldHint == nil || request.fieldHint == "send" {
            draftTask?.cancel()
            drafted = (key, ready)
            hasAutoInserted = false
            apply(ready)
            return
        }
        // A tone tap asks once here and once through the settings notice.
        if phase == .loading, pendingKey == key { return }
        draftTask?.cancel()
        pendingKey = key
        phase = .loading
        hasAutoInserted = false

        // If the main Cue app already pre-drafted replies with the downloaded MLX
        // model during Back Tap capture (and the tone still matches), use them
        // directly — zero network, zero latency, and well under the keyboard RAM cap.
        if let preDrafted = capture?.variants,
           !preDrafted.isEmpty,
           capture?.draftedStyle == nil || capture?.draftedStyle == resolvedStyle {
            NSLog("[Cadence] keyboard using pre-drafted local replies (%@)", capture?.engine ?? "local")
            applyOnDevice(preDrafted)
            return
        }

        let selectedEngine = store.engine
        let hadPreDrafted = !(capture?.variants?.isEmpty ?? true)

        draftTask = Task { [weak self] in
            guard let self else { return }

            // The Cadence service drafts first: it reads who said what and keeps
            // the language of the chat. The phone's own model is the fallback.
            var serverFailure: String?
            if selectedEngine == .server {
                do {
                    let response = try await client.draft(request)
                    guard !Task.isCancelled else { return }
                    if !response.variants.isEmpty { self.drafted = (key, response) }
                    self.apply(response)
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    serverFailure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    NSLog("[Cadence] server drafting failed: %@", serverFailure ?? "")
                }
            }

            switch await OnDeviceDrafter.draft(request) {
            case .drafted(let onDeviceVariants, let engine)
                where !onDeviceVariants.isEmpty:
                guard !Task.isCancelled else { return }
                NSLog("[Cadence] keyboard drafted with %@", engine)
                self.applyOnDevice(onDeviceVariants)
                return
            case .drafted(_, let engine):
                NSLog("[Cadence] on-device drafting returned nothing usable via %@", engine)
            case .unavailable(let reason):
                NSLog("[Cadence] on-device drafting unavailable: %@", reason)
            }

            guard !Task.isCancelled else { return }
            self.variants = []
            switch selectedEngine {
            case .localModel:
                self.phase = .failed(
                    hadPreDrafted
                        ? "Double-tap the back of your phone to re-draft with your local model in this tone."
                        : "Double-tap the back of your phone to draft locally with your downloaded model."
                )
            case .apple:
                self.phase = .failed(
                    "Apple Intelligence isn't available on this iPhone. Switch to Downloaded model in Cadence to draft locally."
                )
            case .server:
                self.phase = .failed(serverFailure ?? "Cadence could not draft a reply.")
            }
        }
    }

    /// Applies on-device drafts. The phone has no equivalent of the server's
    /// `suggested_action` or `understanding` passes, so those stay at their
    /// defaults rather than showing an action that nothing computed.
    private func applyOnDevice(_ onDeviceVariants: [Variant]) {
        let usable = onDeviceVariants.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !usable.isEmpty else {
            variants = []
            phase = .failed("The on-device model returned no replies.")
            return
        }
        variants = usable
        suggestedAction = SuggestedAction()
        understanding = .empty
        phase = .ready
        autoInsertBest()
    }

    private func apply(_ response: DraftResponse) {
        variants = response.variants.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        suggestedAction = response.suggestedAction
        understanding = response.understanding
        detectedApp = response.understanding.app
        insight = Self.insight(from: response)
        // The server answers `model-failed` with no drafts when its model errors.
        // Say that, instead of showing a canned reply or a vague message.
        if variants.isEmpty {
            phase = .failed(response.engine == "model-failed"
                ? "The model could not write replies. Try again in a moment."
                : "Cadence found nothing to reply to.")
        } else {
            phase = .ready
        }
        autoInsertBest()
    }

    /// The server's own suggestion when it has one, else what the screen is
    /// asking, with the time it mentions.
    private static func insight(from response: DraftResponse) -> String? {
        if let tip = response.proactive.first {
            return tip.subtitle.isEmpty ? tip.title : "\(tip.title): \(tip.subtitle)"
        }
        let u = response.understanding
        let last = u.lastMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !last.isEmpty else { return nil }
        var line = (u.sender.map { "\($0): " } ?? "") + last
        if let time = u.detectedTime, !time.isEmpty { line += " (\(time))" }
        return line
    }

    /// Writes the best variant straight into the text field so the user never has
    /// to pick from options. Runs once per draft cycle.
    private func autoInsertBest() {
        guard !hasAutoInserted, let first = variants.first else { return }
        let text = first.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        hasAutoInserted = true
        removeInserted()
        insertedText = text
        insertText?(text + " ")
        showBanner("Inserted: \(text)")
    }

    // MARK: - Style

    func select(_ newStyle: Style) {
        guard newStyle != style else { return }
        style = newStyle
        store.style = newStyle
        // `/draft` is the only endpoint that takes a style, so a style change is
        // a new request rather than a relabel of the old text. Anything else
        // would show a "Formal" tab containing a flirty sentence.
        if usableCaptureText != nil {
            requestDrafts()
        }
    }

    // MARK: - Using a draft

    func use(_ variant: Variant) {
        let text = variant.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        removeInserted()
        insertedText = text
        insertText?(text)
        store.note(style: variant.style == .auto ? style : variant.style)
        // Keep the bar: the user often wants a different tone for the next
        // sentence, and re-drafting costs a network round trip.
    }

    /// Inserts the draft for the currently selected style, so tapping a tone tab
    /// pastes that tone's reply straight into the text field.
    func useCurrentDraft() {
        guard let variant = variants.first(where: { $0.style == style }) else { return }
        use(variant)
    }

    // MARK: - Dictation

    /// Reads an answer aloud when the user turned that on. Uses the user's
    /// Personal Voice when iOS allows it, else the best installed voice.
    private func speakAloud(_ text: String) {
        guard store.speakReplies else { return }
        let voices = AVSpeechSynthesisVoice.speechVoices()
        let language = String(AVSpeechSynthesisVoice.currentLanguageCode().prefix(2))
        let personal = AVSpeechSynthesizer.personalVoiceAuthorizationStatus == .authorized
            ? voices.first { $0.voiceTraits.contains(.isPersonalVoice) } : nil
        let best = voices
            .filter { $0.language.hasPrefix(language) && $0.quality != .default }
            .max { $0.quality.rawValue < $1.quality.rawValue }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = personal ?? best ?? AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
        // Dictation leaves the shared session set for recording and switched off,
        // which plays nothing. Playback also sounds with the silent switch on.
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true)
        } catch {
            showBanner("Could not play the answer aloud: \(error.localizedDescription)")
            return
        }
        voice.delegate = speechEnd
        voice.stopSpeaking(at: .immediate)
        voice.speak(utterance)
    }

    /// Gives the audio back to other apps when the answer has been read.
    private final class SpeechEnd: NSObject, AVSpeechSynthesizerDelegate {
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
    private let speechEnd = SpeechEnd()

    func dictationStateChanged(listening: Bool) {
        isListening = listening
        if listening { voice.stopSpeaking(at: .immediate) }
        if !listening {
            level = 0
            // A manual stop cancels recognition before a final result arrives.
            // Commit what was heard; this is a no-op when the final already landed.
            commitTranscript()
        }
    }

    /// The web view's analyser reports roughly ten times a second. Clamped and
    /// gated on `isListening` so a callback that lands just after stop cannot
    /// leave the meter stuck lit.
    func dictationLevelChanged(_ newLevel: Float) {
        guard isListening else {
            if level != 0 { level = 0 }
            return
        }
        level = min(max(newLevel, 0), 1)
    }

    func dictationProduced(_ transcript: String, isFinal: Bool) {
        liveTranscript = transcript
        if isFinal {
            commitTranscript()
        }
    }

    /// The transcript is used only at the end of a session; interim results
    /// would run the agent on half a sentence.
    func commitTranscript() {
        let text = liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        liveTranscript = ""
        guard !text.isEmpty else { return }

        // Speak is the only way to dictate, so a transcript is always an
        // instruction. It is never typed into the field.
        agentMode = false
        runAgent(text)
    }

    // MARK: - Agent

    /// Words that mean the request needs a calendar, a mailbox, memory or an
    /// action in another service. The phone's model can only write.
    private static let toolWords = [
        "calendar", "schedule", "meeting", "email", "inbox", "mail", "send ",
        "remind", "remember", "book ", "invite", "what did", "when is", "am i free",
    ]

    /// Routes a spoken instruction. The screen text and the thread go with it,
    /// wherever it is answered:
    /// 1. The Cadence server, when the user picked it or saved an access key.
    ///    It has memory of people, lookups and actions. It redacts card numbers
    ///    and codes before it uses the text.
    /// 2. The phone's own model for plain writing, when there is no server or
    ///    the server fails. Nothing leaves the phone on this path.
    /// Text comes back into the field. A change outside the keyboard comes
    /// back as an action the user must confirm.
    func runAgent(_ instruction: String) {
        problem = nil
        let lowered = instruction.lowercased()
        let needsTools = Self.toolWords.contains { lowered.contains($0) }
        let serverChosen = store.engine == .server
        let serverReady = store.baseURL != nil && (serverChosen || !store.apiKey.isEmpty)
        let screen = usableCaptureText
        let typed = documentContext?()

        // The message Cadence wrote is gone from the field: sent or deleted.
        // What was said for it does not belong to the next one.
        let movedOn = !insertedText.isEmpty && !(typed ?? "").contains(insertedText)
        if movedOn || spokenAt.map({ Date().timeIntervalSince($0) > 120 }) ?? true { spoken = [] }
        spoken = Array((spoken + [instruction]).suffix(4))
        spokenAt = Date()
        let instruction = spoken.count == 1 ? instruction : String((
            "Said earlier in this Speak session:\n" + spoken.dropLast().joined(separator: "\n")
                + "\nSaid now:\n" + instruction
        ).suffix(2000))

        agentBusy = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.agentBusy = false }

            var failure: String?
            if serverReady {
                do {
                    try await self.askServer(instruction, screen: screen, typed: typed)
                    return
                } catch {
                    failure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            }
            if !needsTools, await self.writeOnPhone(instruction, screen: screen, typed: typed) {
                return
            }

            let message: String
            if let failure {
                message = "Speak failed: \(failure)"
            } else if needsTools {
                message = "That needs a connection to Cadence. Check the Status line in the Cadence app."
            } else if let reason = OnDeviceDrafter.availabilityDescription {
                message = "Cadence cannot write right now: \(reason). Check the Status line in the Cadence app."
            } else {
                message = "This iPhone's model did not return text. Try again, or say it another way."
            }
            self.problem = message
            self.showBanner(message)
        }
    }

    private func writeOnPhone(_ instruction: String, screen: String?, typed: String?) async -> Bool {
        let search = fieldHint?() == "search"
        guard let text = await OnDeviceDrafter.follow(
            instruction: instruction, screenText: screen, typed: typed, searchField: search
        ) else {
            return false
        }
        place(text)
        return true
    }

    /// Puts the agent's text in the field. In a search box the text is the
    /// query, so the search is also run: the user asked for results, not for
    /// words to look at.
    /// Takes Cadence's last text out of the field when the field still ends
    /// with it, so a new draft replaces the old one. Text the user typed after
    /// it is left alone.
    private func removeInserted() {
        guard !insertedText.isEmpty, let before = documentContext?() else { return }
        let old = [insertedText + " ", insertedText].first { before.hasSuffix($0) } ?? ""
        for _ in 0..<old.count { deleteBackward?() }
    }

    /// What the user typed, without the draft Cadence put in the field. The
    /// server must not read Cadence's own draft as the user's words.
    private func typedByUser() -> String? {
        guard var typed = documentContext?() else { return nil }
        if let own = [insertedText + " ", insertedText].first(where: { !$0.isEmpty && typed.hasSuffix($0) }) {
            typed.removeLast(own.count)
        }
        return typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : typed
    }

    private func place(_ text: String) {
        let search = fieldHint?() == "search"
        removeInserted()
        insertText?(search ? text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n" : text)
        insertedText = text
    }

    private func askServer(_ instruction: String, screen: String?, typed: String?) async throws {
        var request = AgentRequest(instruction: instruction)
        request.userID = store.userID
        request.userName = store.userName
        request.style = store.resolvedStyle(for: capture?.text, fallback: store.style)
        request.appHint = capture?.appHint ?? (store.appHint.isEmpty ? nil : store.appHint)
        request.fieldHint = fieldHint?()
        request.screenText = screen
        request.threadContext = typed
        request.locale = Locale.current.identifier
        request.clientTime = Date()

        let response = try await client.agent(request)
        detectedApp = response.app
        if !response.text.isEmpty {
            place(response.text)
        }
        if response.pendingAction.isActionable {
            pendingAction = response.pendingAction
        }
        if !response.say.isEmpty {
            insight = response.say
            // Two lines of the bar hold about this much.
            showingAnswer = response.say.count > 90
            speakAloud(response.say)
        }
        if response.text.isEmpty, response.say.isEmpty, !response.pendingAction.isActionable {
            let empty = "Cadence answered, but with nothing. Try again, or say it another way."
            problem = empty
            showBanner(empty)
        }
    }

    /// Speak was pressed while it cannot work: say why, in the top bar and as a banner.
    func showSpeakProblem() {
        guard let reason = status?.reason else { return }
        problem = reason
        showBanner(reason)
    }

    func dictationFailed(_ message: String) {
        agentMode = false
        isListening = false
        level = 0
        showBanner(message)
    }

    // MARK: - Actions

    func tappedAction(_ action: SuggestedAction) {
        guard action.isActionable else { return }
        switch action.kind {
        case .copyToClipboard:
            let text = action.payload.text("text") ?? variants.first?.text ?? ""
            UIPasteboard.general.string = text
            showBanner("Copied to clipboard")
        case .sendEmail:
            // Sending mail from a keyboard would be the one irreversible thing
            // Cue could do without a full app UI in front of it.
            pendingAction = action
        default:
            pendingAction = action
        }
    }

    func confirm(_ action: SuggestedAction) {
        pendingAction = nil
        let slug = action.payload.text("slug") ?? ""
        guard !slug.isEmpty else {
            showBanner("This action has no handler yet.")
            return
        }
        Task { [weak self] in
            guard let self else { return }
            var request = ToolExecuteRequest(slug: slug)
            request.userID = store.userID
            // Agent actions carry the tool's own arguments separately from the
            // fields the confirm card shows.
            if case .object(let arguments)? = action.payload["arguments"] {
                request.arguments = arguments
            } else {
                request.arguments = action.payload
            }
            request.confirm = true
            do {
                let response = try await client.execute(request)
                if response.ok {
                    self.showBanner(response.result.text("message") ?? "Done")
                } else {
                    self.showBanner(response.error ?? "That action did not run.")
                }
            } catch {
                self.showBanner((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    // MARK: - Banner

    func showBanner(_ message: String) {
        banner = message
        bannerTask?.cancel()
        bannerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            self?.banner = nil
        }
    }

    // MARK: - Typing helpers

    func typed(_ text: String) {
        insertText?(shiftActive ? text.uppercased() : text)
        autoShift()
    }

    func backspace() {
        deleteBackward?()
        autoShift()
    }

    /// Shift turns itself on at the start of a field and after a sentence, as
    /// on the system keyboard. Not in email, URL or search fields.
    func autoShift() {
        if let hint = fieldHint?(), hint != "send" {
            shiftActive = false
            return
        }
        let before = documentContext?() ?? ""
        shiftActive = before.isEmpty || before.hasSuffix("\n")
            || [". ", "? ", "! "].contains(where: before.hasSuffix)
    }

    func toggleShift() {
        shiftActive.toggle()
    }
}
