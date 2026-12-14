//
//  ShareViewController.swift
//  CueShare
//
//  The capture step of "Back Tap once, type anywhere".
//
//  iOS gives a keyboard extension no way to take a screenshot, so capturing is
//  the one job that has to happen outside it. The sanctioned path is Back Tap →
//  a Shortcut that shares the screenshot here. This extension reads the image
//  with the phone's own Vision framework, sends only the text to the server, and
//  writes the resulting capture into the App Group where the keyboard already
//  looks for it.
//
//  Two rules shape the UI:
//
//  * An extension that shows a blank white screen gets cancelled by the user
//    before the upload finishes, and then the keyboard has nothing. So there is
//    always a label saying what is happening and a Cancel button that works.
//  * Nothing here is allowed to throw up into a crash dialogue. Every failure
//    ends as a readable sentence plus a "Try again" button.
//

import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {

    private let store = CueStore.shared
    private let client = CueClient.shared

    private let card = UIView()
    private let titleLabel = UILabel()
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let retryButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)

    /// The image or text the host handed us, kept so "Try again" does not need a
    /// second trip through the item provider.
    private var pendingImage: UIImage?
    private var pendingText: String?

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        buildInterface()
        Task { await begin() }
    }

    // MARK: - Interface

    private func buildInterface() {
        view.backgroundColor = UIColor.black.withAlphaComponent(0.28)

        card.backgroundColor = .systemBackground
        card.layer.cornerRadius = 18
        card.layer.cornerCurve = .continuous
        card.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.text = "Cadence"
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textAlignment = .center

        statusLabel.text = "Reading this screen…"
        statusLabel.font = .systemFont(ofSize: 14)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center

        spinner.startAnimating()

        retryButton.setTitle("Try again", for: .normal)
        retryButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        retryButton.isHidden = true
        retryButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)

        cancelButton.setTitle("Cancel", for: .normal)
        cancelButton.setTitleColor(.secondaryLabel, for: .normal)
        cancelButton.titleLabel?.font = .systemFont(ofSize: 15)
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [titleLabel, statusLabel, spinner, retryButton, cancelButton])
        stack.axis = .vertical
        stack.spacing = 10
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        view.addSubview(card)

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: 320),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),

            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 22),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -18),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),

            cancelButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
        ])
    }

    private func setBusy(_ text: String) {
        retryButton.isHidden = true
        spinner.isHidden = false
        spinner.startAnimating()
        statusLabel.textColor = .secondaryLabel
        statusLabel.text = text
    }

    private func setFailure(_ text: String) {
        spinner.stopAnimating()
        spinner.isHidden = true
        retryButton.isHidden = false
        statusLabel.textColor = .label
        statusLabel.text = text
    }

    // MARK: - Flow

    @MainActor
    private func begin() async {
        guard let shared = await loadSharedItem() else {
            setFailure("Nothing to read. Share a screenshot or some text with Cadence.")
            return
        }

        // A text share skips OCR entirely: it is already text, and running Vision
        // on it would be work with no result.
        switch shared {
        case .text(let text):
            pendingText = text
            pendingImage = nil
            await upload(ocrText: text, image: nil)
        case .image(let image):
            pendingImage = image
            pendingText = nil
            let text = await ScreenOCR.text(from: image)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                // Vision found nothing. The image still goes up so the server can
                // try its own reader instead of the user getting a dead end.
                await upload(ocrText: nil, image: image)
                return
            }
            await upload(ocrText: text, image: image)
        }
    }

    private func upload(ocrText: String?, image: UIImage?) async {
        // Honor local-only engines strictly: never contact the Cue server when
        // the user selected the downloaded MLX model or Apple Intelligence.
        if store.engine != .server {
            let trimmed = ocrText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty else {
                setFailure("Cadence could not find words on this screen. Try a screenshot with a conversation in it.")
                return
            }
            let capture = ScreenCapture(
                appHint: store.appHint.isEmpty ? nil : store.appHint,
                text: trimmed,
                redactions: [],
                engine: "device"
            )
            store.saveCapture(capture)
            complete()
            return
        }

        if let ocrText, let same = store.repeatedCapture(ocr: ocrText) {
            store.saveCapture(same)
            complete()
            return
        }

        setBusy(ocrText == nil ? "Reading the image…" : "Understanding the conversation…")

        var request = VisionRequest()
        request.userID = store.userID
        request.appHint = store.appHint.isEmpty ? nil : store.appHint
        if let ocrText, !ocrText.isEmpty {
            request.ocrText = ocrText
        }
        if let image {
            // The image tells the model which bubbles are the user's own.
            request.imageB64 = ScreenOCR.jpegBase64(from: image)
        }

        guard request.ocrText != nil || request.imageB64 != nil else {
            setFailure("Cadence could not read anything in that screenshot.")
            return
        }

        let draftRequest = store.captureDraftRequest(ocr: ocrText)
        request.draft = draftRequest

        do {
            let response = try await client.vision(request)
            let text = response.screenText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                setFailure("Cadence could not find words on this screen. Try a screenshot with a conversation in it.")
                return
            }

            var capture = ScreenCapture(
                appHint: store.appHint.isEmpty ? nil : store.appHint,
                text: text,
                redactions: response.redactions,
                engine: response.engine,
                ocr: ocrText
            )
            capture.drafted = response.drafted
            capture.draftedStyle = draftRequest.style
            // `saveCapture` posts the Darwin notification the running keyboard is
            // listening for, so the reply bar appears without closing this sheet.
            store.saveCapture(capture)
            complete()
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            setFailure(message)
        }
    }

    @objc private func retryTapped() {
        Task {
            if let text = pendingText {
                await upload(ocrText: text, image: nil)
            } else if let image = pendingImage {
                let text = await ScreenOCR.text(from: image)
                await upload(
                    ocrText: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text,
                    image: image
                )
            } else {
                await begin()
            }
        }
    }

    @objc private func cancelTapped() {
        extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }

    private func complete() {
        spinner.stopAnimating()
        statusLabel.text = "Ready in your keyboard."
        // Give the confirmation a beat to be readable; the App Group write has
        // already happened, so nothing is lost if the host tears us down first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
        }
    }

    // MARK: - Host input

    private enum SharedItem {
        case image(UIImage)
        case text(String)
    }

    /// Walks the extension items in the order the host listed them. A screenshot
    /// arrives as an image; a selected paragraph arrives as text. Both can be
    /// present, and the first usable one wins.
    @MainActor
    private func loadSharedItem() async -> SharedItem? {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else { return nil }
        let providers = items.compactMap(\.attachments).flatMap { $0 }
        guard !providers.isEmpty else { return nil }

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
               let image = await loadImage(from: provider) {
                return .image(image)
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
               let text = await loadText(from: provider),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .text(text)
            }
        }
        return nil
    }

    private func loadImage(from provider: NSItemProvider) async -> UIImage? {
        let item: NSSecureCoding? = await load(provider, type: UTType.image.identifier)
        switch item {
        case let image as UIImage:
            return image
        case let data as Data:
            return UIImage(data: data)
        case let url as URL:
            guard let data = try? Data(contentsOf: url) else { return nil }
            return UIImage(data: data)
        default:
            // Some hosts hand back a file URL string rather than a URL.
            if let raw = item as? String, let url = URL(string: raw),
               let data = try? Data(contentsOf: url) {
                return UIImage(data: data)
            }
            return nil
        }
    }

    private func loadText(from provider: NSItemProvider) async -> String? {
        if let item = await load(provider, type: UTType.plainText.identifier) {
            if let text = item as? String { return text }
            if let data = item as? Data { return String(data: data, encoding: .utf8) }
            if let url = item as? URL { return try? String(contentsOf: url, encoding: .utf8) }
        }
        // Fall back to the provider's own representation loader, which handles
        // the URL-typed text items some apps hand to share sheets.
        return await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                switch item {
                case let text as String:
                    continuation.resume(returning: text)
                case let data as Data:
                    continuation.resume(returning: String(data: data, encoding: .utf8))
                default:
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func load(_ provider: NSItemProvider, type: String) async -> NSSecureCoding? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, _ in
                continuation.resume(returning: item as? NSSecureCoding)
            }
        }
    }
}
