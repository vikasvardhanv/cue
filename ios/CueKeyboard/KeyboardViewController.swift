//
//  KeyboardViewController.swift
//  CueKeyboard
//
//  The bridge between the host app's text field and the SwiftUI keyboard.
//
//  Everything UIKit-shaped lives here on purpose. `KeyboardViewModel` holds no
//  reference to `textDocumentProxy`, so text is inserted in exactly two lines in
//  this file — `insertText` and `deleteBackward`. If anything ever types into a
//  message the user did not ask for, there are two places to look.
//
//  The microphone is the other reason this class exists: `AVAudioEngine` input is
//  unavailable in an extension, so a hidden `WKWebView` captures audio and hands
//  it to `DictationController`. The web view must be in the hierarchy to be
//  allowed to capture, so it is attached at 1x1 and effectively transparent
//  rather than kept offscreen or hidden — both of those silently stop capture.
//

import SwiftUI
import UIKit
import WebKit

final class KeyboardViewController: UIInputViewController {

    private let model = KeyboardViewModel()
    private let hosting = UIHostingController(rootView: AnyView(EmptyView()))

    private var webView: WKWebView?
    private var dictation: DictationController?
    private var heightConstraint: NSLayoutConstraint?

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = .clear

        let root = KeyboardRootView(model: model)
        hosting.rootView = AnyView(root)
        hosting.view.backgroundColor = .clear
        addChild(hosting)
        view.addSubview(hosting.view)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        hosting.didMove(toParent: self)

        // The host sizes the keyboard from the input view's height. A high-priority
        // constant is the only reliable way to ask for the space the QWERTY needs;
        // the system still wins if it must.
        let constraint = view.heightAnchor.constraint(equalToConstant: preferredHeight)
        constraint.priority = UILayoutPriority(999)
        constraint.isActive = true
        heightConstraint = constraint

        wireModel()
        installDictation()

        observeCapture()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        Self.current = self
        model.reportFullAccess(hasFullAccess)
        model.refresh()
        model.autoShift()
        if !hasFullAccess {
            // Without Full Access the keyboard cannot open a socket or the mic.
            // Saying so here beats a suggestion bar that spins forever.
            model.showBanner("Turn on Full Access for Cadence to read your screen.")
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        model.keyboardClosed()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let desired = preferredHeight
        if heightConstraint?.constant != desired {
            heightConstraint?.constant = desired
        }
    }

    private var preferredHeight: CGFloat {
        // Landscape keyboards are given much less room; the bar and two rows are
        // what survives, which is still a usable keyboard.
        traitCollection.verticalSizeClass == .compact ? 232 : 272
    }

    deinit {
        // Do not leave a closure pointing at a dead controller: the next keyboard
        // instance re-registers a fresh one.
        if DictationSignal.shared.owner === self {
            DictationSignal.shared.owner = nil
            DictationSignal.shared.start = nil
            DictationSignal.shared.stop = nil
        }
    }

    // MARK: - Wiring

    /// The one place the model learns how to touch the document. Each closure is
    /// a single proxy call — no derived state, no caching, nothing that could
    /// drift from what the text field actually contains.
    private func wireModel() {
        model.insertText = { [weak self] text in
            guard !text.isEmpty else { return }
            self?.textDocumentProxy.insertText(text)
        }

        model.deleteBackward = { [weak self] in
            self?.textDocumentProxy.deleteBackward()
        }

        model.hasTextBeforeCursor = { [weak self] in
            self?.textDocumentProxy.documentContextBeforeInput?.isEmpty == false
        }

        model.documentContext = { [weak self] in
            // Only the text before the cursor: the screen capture already covers
            // the conversation, and the tail after the cursor is usually a draft
            // the user has not sent yet.
            self?.textDocumentProxy.documentContextBeforeInput
        }

        model.fieldHint = { [weak self] in
            guard let proxy = self?.textDocumentProxy else { return nil }
            switch proxy.keyboardType {
            case .emailAddress: return "email"
            case .URL: return "url"
            case .webSearch: return "search"
            default: break
            }
            switch proxy.returnKeyType {
            case .send: return "send"
            case .search, .google, .yahoo: return "search"
            default: return nil
            }
        }

        model.returnKeyLabel = { [weak self] in
            switch self?.textDocumentProxy.returnKeyType {
            case .send: return "send"
            case .search, .google, .yahoo: return "search"
            case .go: return "go"
            case .done: return "done"
            case .next: return "next"
            case .join: return "join"
            default: return "return"
            }
        }

        model.nextKeyboard = { [weak self] in
            self?.advanceToNextInputMode()
        }

        model.needsInputModeSwitch = { [weak self] in
            self?.needsInputModeSwitchKey ?? false
        }
    }

    /// The keyboard on screen. iOS makes a new controller for each text field
    /// while the process lives on, so the notification handlers are registered
    /// once for the process and always reach the newest controller.
    private static weak var current: KeyboardViewController?
    private static var isObserving = false
    private static var settingsRefresh: DispatchWorkItem?

    private func observeCapture() {
        Self.current = self
        guard !Self.isObserving else { return }
        Self.isObserving = true
        _ = CueNotifications.observe(CueNotifications.captureDidChange) {
            Self.current?.model.captureDidChange()
        }
        _ = CueNotifications.observe(CueNotifications.settingsDidChange) {
            // The app saves several settings in a row and each one posts. One
            // refresh after the last of them is enough.
            Self.settingsRefresh?.cancel()
            let work = DispatchWorkItem { Self.current?.model.refresh() }
            Self.settingsRefresh = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        }
    }

    // MARK: - Dictation

    private func installDictation() {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        // Capture must not require a user gesture: the page is started from Swift
        // the instant the mic key is tapped.
        configuration.mediaTypesRequiringUserActionForPlayback = []

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.translatesAutoresizingMaskIntoConstraints = false
        // 1x1 and almost transparent. `isHidden` or a zero frame stops WebKit's
        // capture stack from running, which reads to the user as "the mic key
        // does nothing".
        webView.alpha = 0.02
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.widthAnchor.constraint(equalToConstant: 1),
            webView.heightAnchor.constraint(equalToConstant: 1),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        let controller = DictationController(webView: webView)
        controller.delegate = self
        self.webView = webView
        self.dictation = controller

        DictationSignal.shared.owner = self
        DictationSignal.shared.start = { [weak self] in self?.startDictation() }
        DictationSignal.shared.stop = { [weak self] in self?.stopDictation() }
    }

    private func startDictation() {
        guard let dictation else { return }
        guard hasFullAccess else {
            model.dictationFailed("Turn on Full Access for Cadence, then tap the mic again.")
            return
        }
        dictation.start()
    }

    private func stopDictation() {
        dictation?.stop()
    }
}

// MARK: - DictationControllerDelegate

extension KeyboardViewController: DictationControllerDelegate {

    func dictationDidChangeState(_ controller: DictationController, listening: Bool) {
        model.dictationStateChanged(listening: listening)
    }

    func dictationDidProduce(_ controller: DictationController, transcript: String, isFinal: Bool) {
        model.dictationProduced(transcript, isFinal: isFinal)
    }

    func dictationDidFail(_ controller: DictationController, message: String) {
        model.dictationFailed(message)
    }

    func dictationDidUpdateLevel(_ controller: DictationController, level: Float) {
        model.dictationLevelChanged(level)
    }
}
