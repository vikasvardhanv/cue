//
//  CaptureScreenIntent.swift
//  Cue
//
//  The Back Tap entry point.
//
//  A keyboard extension cannot see the screen, so the screenshot has to be taken
//  outside it. iOS' sanctioned route is Shortcuts: Take Screenshot → this intent.
//  The image never leaves the phone as an image; it is read with Vision here and
//  only the text is sent to the server, which redacts it again before replying.
//

import AppIntents
import UIKit

struct CaptureScreenIntent: AppIntent {

    static var title: LocalizedStringResource = "Capture Screen with Cadence"

    static var description = IntentDescription(
        "Reads the current screen and leaves the text for the Cadence keyboard, so replies are ready before you start typing.",
        categoryName: "Capture"
    )

    /// The point of Back Tap is speed, so the app must not come to the front.
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Screenshot",
               description: "The image to read. Wire this to the Take Screenshot action.",
               supportedTypeIdentifiers: ["public.image"])
    var screenshot: IntentFile?

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let file = screenshot, let image = UIImage(data: file.data) else {
            throw CaptureProblem(message: "Cadence needs the screenshot. In Shortcuts, add Take Screenshot and put it before Capture Screen with Cadence, then set Cadence's Screenshot field to Take Screenshot's output. Or take a screenshot and share it to Cadence.")
        }

        let store = CueStore.shared
        let appHint = store.appHint.isEmpty ? nil : store.appHint
        let onDeviceText = await ScreenOCR.text(from: image)
        let trimmed = onDeviceText.trimmingCharacters(in: .whitespacesAndNewlines)

        guard trimmed.count >= 8 else {
            throw CaptureProblem(message: "Cadence could not find text on that screen. A photo or a video has nothing to reply to.")
        }

        // Honor the selected engine strictly so local modes never touch the network.
        switch store.engine {
        case .localModel:
            let localModels = LocalModelStore()
            let chosen = LocalModelCatalog.model(withID: store.localModelID) ?? LocalModelCatalog.recommended
            guard localModels.isReadyOnDisk(chosen.id) else {
                store.saveCapture(
                    ScreenCapture(appHint: appHint, text: trimmed, redactions: [], engine: "device")
                )
                throw CaptureProblem(message: "Cadence read the screen, but \(chosen.name) is not downloaded yet. Open Cadence to download it.")
            }

            let resolvedStyle = store.resolvedStyle(for: trimmed, fallback: store.style)
            var draftRequest = DraftRequest()
            draftRequest.userID = store.userID
            draftRequest.userName = store.userName
            draftRequest.style = resolvedStyle
            draftRequest.screenText = trimmed
            draftRequest.appHint = appHint
            draftRequest.variants = 3
            draftRequest.locale = Locale.current.identifier
            draftRequest.clientTime = Date()

            do {
                let result = try await MLXLocalDrafter.shared.draft(
                    draftRequest,
                    model: chosen,
                    directory: localModels.localDirectory(for: chosen.id),
                    hub: localModels.hub
                )
                store.saveCapture(
                    ScreenCapture(
                        appHint: appHint,
                        text: trimmed,
                        redactions: [],
                        engine: "mlx:\(result.engine)",
                        variants: result.variants,
                        draftedStyle: resolvedStyle
                    )
                )
                return .result()
            } catch {
                NSLog("[Cadence] local MLX draft during Back Tap failed: %@", error.localizedDescription)
                store.saveCapture(
                    ScreenCapture(appHint: appHint, text: trimmed, redactions: [], engine: "device")
                )
                throw CaptureProblem(message: "Cadence read the screen locally, but \(chosen.name) could not draft replies right now.")
            }

        case .apple:
            store.saveCapture(
                ScreenCapture(appHint: appHint, text: trimmed, redactions: [], engine: "device")
            )
            return .result()

        case .server:
            if let same = store.repeatedCapture(ocr: trimmed) {
                store.saveCapture(same)
                return .result()
            }
            var request = VisionRequest()
            request.userID = store.userID
            request.appHint = appHint
            request.ocrText = trimmed
            // The image tells the model which bubbles are the user's own.
            request.imageB64 = ScreenOCR.jpegBase64(from: image)
            let draftRequest = store.captureDraftRequest(ocr: trimmed)
            request.draft = draftRequest

            do {
                let response = try await CueClient.shared.vision(request)
                var capture = ScreenCapture(
                    appHint: appHint,
                    text: response.screenText,
                    redactions: response.redactions,
                    engine: response.engine,
                    ocr: trimmed
                )
                capture.drafted = response.drafted
                capture.draftedStyle = draftRequest.style
                store.saveCapture(capture)
                return .result()
            } catch {
                // The server may be down or the key wrong. Keep the on-device read so
                // the keyboard can still draft locally instead of doing nothing.
                store.saveCapture(
                    ScreenCapture(appHint: appHint, text: trimmed, redactions: [], engine: "device")
                )
                return .result()
            }
        }
    }
}

/// Shown by Shortcuts when a capture cannot go on. A capture that worked says
/// nothing: the reply shows up in the keyboard.
struct CaptureProblem: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

// MARK: - Shortcuts

/// iOS has no API to create or install a shortcut, so this is the closest thing
/// available: registering the action here makes Cue appear in the Shortcuts app
/// without the user hunting for it under Apps, and gives it ready-made phrases
/// for Siri. The shortcut itself still has to be assembled once, by hand, which
/// is what the setup screen walks through.
struct CueShortcuts: AppShortcutsProvider {

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CaptureScreenIntent(),
            phrases: [
                "Capture the screen with \(.applicationName)",
                "Read this screen with \(.applicationName)",
                "Use \(.applicationName) on this screen"
            ],
            shortTitle: "Capture Screen",
            systemImageName: "camera.viewfinder"
        )
    }

    static var shortcutTileColor: ShortcutTileColor = .blue
}
