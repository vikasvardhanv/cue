//
//  CueHealth.swift
//  Shared
//
//  One place that decides whether Speak can work, and names the first thing
//  to fix when it cannot. The keyboard shows the light on Speak; the app shows
//  every check on Home. Both read the same result.
//

import Foundation
import AVFAudio
import Speech
import SwiftUI

/// green = ready, yellow = works with a limit, red = does not work.
enum CueLight: Int, Comparable, Sendable {
    case down, partial, ready

    static func < (lhs: CueLight, rhs: CueLight) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct CueCheck: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let light: CueLight
    /// One sentence that says what is true now, and what to do if it is not ready.
    let detail: String
}

/// Whether Speak works. Speak needs the keyboard, Full Access and speech
/// recognition, plus a model: the server, or else this iPhone's own model.
struct CueStatus: Equatable, Sendable {
    let checks: [CueCheck]
    let light: CueLight
    /// The first thing to fix, or nil when everything is ready.
    let reason: String?

    static func evaluate(keyboard: CueCheck, fullAccess: CueCheck, microphone: CueCheck? = nil, speech: CueCheck,
                         server: CueCheck, phone: CueCheck) -> CueStatus {
        let required = [keyboard, fullAccess] + (microphone.map { [$0] } ?? []) + [speech]
        let modelLight: CueLight = server.light == .ready ? .ready : (phone.light == .ready ? .partial : .down)
        let light = min(required.map(\.light).min() ?? .down, modelLight)

        let reason: String?
        if light == .ready {
            reason = nil
        } else if let blocker = required.first(where: { $0.light != .ready }) {
            reason = "\(blocker.title): \(blocker.detail)"
        } else if server.light != .ready {
            let tail = phone.light == .ready ? " Replies use this iPhone for now." : ""
            reason = "\(server.title): \(server.detail)\(tail)"
        } else {
            reason = nil
        }
        return CueStatus(checks: required + [server, phone], light: light, reason: reason)
    }
}

/// The colours a user learns once: green, yellow, red.
enum CueLightColor {
    static func color(_ light: CueLight) -> Color {
        switch light {
        case .ready: return .green
        case .partial: return .yellow
        case .down: return .red
        }
    }

    static func word(_ light: CueLight) -> String {
        switch light {
        case .ready: return "Ready"
        case .partial: return "Limited"
        case .down: return "Not working"
        }
    }
}

enum CueHealth {

    /// `keyboardEnabled` is nil when iOS does not let us read the keyboard list.
    static func keyboardCheck(enabled: Bool?) -> CueCheck {
        switch enabled {
        case true?:
            return CueCheck(id: "keyboard", title: "Keyboard", light: .ready, detail: "Cadence is in your keyboard list.")
        case false?:
            return CueCheck(id: "keyboard", title: "Keyboard", light: .down,
                            detail: "Add Cadence in Settings, General, Keyboard, Keyboards.")
        case nil:
            return CueCheck(id: "keyboard", title: "Keyboard", light: .partial,
                            detail: "Not confirmed. Check Settings, General, Keyboard, Keyboards.")
        }
    }

    /// `granted` is what the keyboard reported last time it opened. Nil until then.
    static func fullAccessCheck(granted: Bool?) -> CueCheck {
        switch granted {
        case true?:
            return CueCheck(id: "fullAccess", title: "Full Access", light: .ready, detail: "On.")
        case false?:
            return CueCheck(id: "fullAccess", title: "Full Access", light: .down,
                            detail: "Off. Turn it on in Settings, General, Keyboard, Keyboards, Cadence.")
        case nil:
            return CueCheck(id: "fullAccess", title: "Full Access", light: .partial,
                            detail: "Unknown until the keyboard opens in a text field once.")
        }
    }

    /// Read in the app only. The app asks for the microphone, because a
    /// keyboard cannot show the system prompt.
    static func microphoneCheck() -> CueCheck {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return CueCheck(id: "microphone", title: "Microphone", light: .ready, detail: "Allowed.")
        case .undetermined:
            return CueCheck(id: "microphone", title: "Microphone", light: .down,
                            detail: "Not allowed yet. Tap Allow in the Cadence app, Settings tab.")
        default:
            return CueCheck(id: "microphone", title: "Microphone", light: .down,
                            detail: "Off. Turn it on in Settings, Privacy and Security, Microphone, Cadence.")
        }
    }

    static func speechCheck() -> CueCheck {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            let online = SFSpeechRecognizer()?.isAvailable == true
            return online
                ? CueCheck(id: "speech", title: "Speech recognition", light: .ready, detail: "Allowed.")
                : CueCheck(id: "speech", title: "Speech recognition", light: .partial,
                           detail: "Allowed, but the recognizer is offline right now.")
        case .notDetermined:
            return CueCheck(id: "speech", title: "Speech recognition", light: .down,
                            detail: "Not allowed yet. Open the Cadence app once and tap Allow.")
        case .denied, .restricted:
            return CueCheck(id: "speech", title: "Speech recognition", light: .down,
                            detail: "Off. Turn it on in Settings, Privacy and Security, Speech Recognition, Cadence.")
        @unknown default:
            return CueCheck(id: "speech", title: "Speech recognition", light: .down, detail: "Unknown state.")
        }
    }

    /// Calls the authenticated `/health`, so a wrong access key shows up here
    /// rather than on the first Speak. Unauthenticated `/capabilities` cannot
    /// tell a bad key from a good one.
    static func serverCheck(client: CueClient, hasAddress: Bool) async -> CueCheck {
        guard hasAddress else {
            return CueCheck(id: "server", title: "Cadence service", light: .down,
                            detail: "Not set up on this phone. Open the Cadence app.")
        }
        do {
            let health = try await client.health()
            _ = health
            return CueCheck(id: "server", title: "Cadence service", light: .ready, detail: "Connected.")
        } catch CueError.badStatus(401, _) {
            return CueCheck(id: "server", title: "Cadence service", light: .down,
                            detail: "Cadence could not sign in to its service. Update the app.")
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return CueCheck(id: "server", title: "Cadence service", light: .down, detail: message)
        }
    }

    /// This iPhone's own model. Only used when the server is not ready.
    static func phoneCheck() -> CueCheck {
        if let reason = OnDeviceDrafter.availabilityDescription {
            return CueCheck(id: "phone", title: "This iPhone", light: .partial,
                            detail: "Not available: \(reason).")
        }
        return CueCheck(id: "phone", title: "This iPhone", light: .ready, detail: "Apple on-device model is ready.")
    }
}
