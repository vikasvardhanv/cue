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

    /// True while the Speak key owns the mic: what is said goes to the agent
    /// as an instruction instead of into the text field.
    @Published var agentMode = false
    @Published private(set) var agentBusy = false
    /// The app the server recognised from the last capture, shown in the bar.
    @Published private(set) var detectedApp: String?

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
    var nextKeyboard: (() -> Void)?
    var needsInputModeSwitch: (() -> Bool)?

    // MARK: - Private

    private let store: CueStore
    private let client: CueClient
    private var draftTask: Task<Void, Never>?
    private var bannerTask: Task<Void, Never>?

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
        let latest = store.freshCapture()
        self.capture = latest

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

        draftTask?.cancel()
        phase = .loading
        hasAutoInserted = false

        var request = DraftRequest()
        request.userID = store.userID
        request.userName = store.userName
        // A tone saved for the person on screen wins over the global picker.
        let resolvedStyle = store.resolvedStyle(for: capture?.text, fallback: store.style)
        request.style = resolvedStyle
        request.screenText = screenText
        request.appHint = capture?.appHint ?? (store.appHint.isEmpty ? nil : store.appHint)
        request.fieldHint = fieldHint?()
        request.threadContext = documentContext?()
        request.locale = Locale.current.identifier
        request.clientTime = Date()

        // If the main Cue app already pre-drafted replies with the downloaded MLX
        // model during Back Tap capture (and the tone still matches), use them
        // directly — zero network, zero latency, and well under the keyboard RAM cap.
        if let preDrafted = capture?.variants,
           !preDrafted.isEmpty,
           capture?.draftedStyle == nil || capture?.draftedStyle == resolvedStyle {
            NSLog("[Cue] keyboard using pre-drafted local replies (%@)", capture?.engine ?? "local")
            applyOnDevice(preDrafted)
            return
        }

        let selectedEngine = store.engine
        let hadPreDrafted = !(capture?.variants?.isEmpty ?? true)

        draftTask = Task { [weak self] in
            guard let self else { return }

            // Try Apple Intelligence on-device when available.
            switch await OnDeviceDrafter.draft(request) {
            case .drafted(let onDeviceVariants, let engine)
                where !onDeviceVariants.isEmpty:
                guard !Task.isCancelled else { return }
                NSLog("[Cue] keyboard drafted with %@", engine)
                self.applyOnDevice(onDeviceVariants)
                return
            case .drafted(_, let engine):
                NSLog("[Cue] on-device drafting returned nothing usable via %@", engine)
            case .unavailable(let reason):
                NSLog("[Cue] on-device drafting unavailable: %@", reason)
            }

            guard !Task.isCancelled else { return }

            // Never fall back to the remote Cue server when the user selected a
            // local-only engine.
            switch selectedEngine {
            case .localModel:
                self.variants = []
                self.phase = .failed(
                    hadPreDrafted
                        ? "Double-tap the back of your phone to re-draft with your local model in this tone."
                        : "Double-tap the back of your phone to draft locally with your downloaded model."
                )
                return
            case .apple:
                self.variants = []
                self.phase = .failed(
                    "Apple Intelligence isn't available on this iPhone. Switch to Downloaded model in Cue to draft locally."
                )
                return
            case .server:
                break
            }

            do {
                let response = try await client.draft(request)
                guard !Task.isCancelled else { return }
                self.apply(response)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                self.phase = .failed(message)
                self.variants = []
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
        phase = variants.isEmpty ? .failed("The server returned no drafts.") : .ready
        autoInsertBest()
    }

    /// Writes the best variant straight into the text field so the user never has
    /// to pick from options. Runs once per draft cycle.
    private func autoInsertBest() {
        guard !hasAutoInserted, let first = variants.first else { return }
        let text = first.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        hasAutoInserted = true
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

    func dictationStateChanged(listening: Bool) {
        isListening = listening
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
    /// would type and retype the same sentence. From the mic key it is inserted
    /// as text. From the Speak key it is an instruction for the agent.
    func commitTranscript() {
        let text = liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        liveTranscript = ""
        guard !text.isEmpty else { return }

        if agentMode {
            agentMode = false
            runAgent(text)
            return
        }

        insertText?(text.hasSuffix(".") || text.hasSuffix("?") || text.hasSuffix("!") ? text : text + " ")
    }

    // MARK: - Agent

    /// Sends a spoken instruction to the agent with whatever the keyboard can
    /// see. Text comes back into the field; anything that would change something
    /// outside the keyboard comes back as an action the user must confirm.
    func runAgent(_ instruction: String) {
        // A local-only engine never calls the server. The best it can do is the
        // reply the Cue app drafted on device at capture time.
        guard store.engine == .server else {
            if usableCaptureText != nil {
                requestDrafts()
            } else {
                showBanner("Tool actions need the Cue server. Switch Engine to Server in Cue.")
            }
            return
        }

        var request = AgentRequest(instruction: instruction)
        request.userID = store.userID
        request.userName = store.userName
        request.style = store.resolvedStyle(for: capture?.text, fallback: store.style)
        request.appHint = capture?.appHint ?? (store.appHint.isEmpty ? nil : store.appHint)
        request.fieldHint = fieldHint?()
        request.screenText = usableCaptureText
        request.threadContext = documentContext?()
        request.locale = Locale.current.identifier
        request.clientTime = Date()

        agentBusy = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.agentBusy = false }
            do {
                let response = try await client.agent(request)
                self.detectedApp = response.app
                if !response.text.isEmpty {
                    self.insertText?(response.text)
                    self.insertedText = response.text
                }
                if response.pendingAction.isActionable {
                    self.pendingAction = response.pendingAction
                }
                if !response.say.isEmpty {
                    self.showBanner(response.say)
                }
            } catch {
                self.showBanner((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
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
        if shiftActive { shiftActive = false }
    }

    func backspace() {
        deleteBackward?()
    }

    func toggleShift() {
        shiftActive.toggle()
    }
}
