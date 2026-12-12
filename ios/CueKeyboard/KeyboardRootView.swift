//
//  KeyboardRootView.swift
//  CueKeyboard
//
//  The whole keyboard. One view tree, no navigation, no sheet presentation.
//
//  Layout mirrors Apple's keyboard exactly — same QWERTY grid, same bottom row
//  (123 • globe/AI • mic • space • @ • . • return). Above the keys, an input
//  bar shows the drafted text with the AI/mic button on the right, then the
//  tone strip (Formal/Casual/Flirty), then the three reply variant chips.
//
//  Confirmation is an inline card rather than `.sheet`: presenting a modal from
//  a keyboard extension is unreliable across hosts, and a confirm panel that
//  sometimes fails to appear is worse than one that is always drawn in place.
//

import SwiftUI

struct KeyboardRootView: View {

    @ObservedObject var model: KeyboardViewModel

    private let sidePadding: CGFloat = 5
    private let keySpacing: CGFloat = 6

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                keyboard(width: proxy.size.width)
                    .frame(maxHeight: .infinity)

                if model.needsInputModeSwitch?() == true {
                    NextKeyboardRow(model: model, width: proxy.size.width)
                        .frame(height: 34)
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGray4))
            .overlay(alignment: .bottom) {
                if let action = model.pendingAction {
                    ConfirmCard(
                        action: action,
                        onConfirm: { model.confirm(action) },
                        onCancel: { model.pendingAction = nil }
                    )
                    .padding(10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .overlay(alignment: .top) {
                if let banner = model.banner {
                    Text(banner)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.black.opacity(0.82)))
                        .padding(.top, 4)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.18), value: model.pendingAction != nil)
            .animation(.easeOut(duration: 0.2), value: model.banner)
        }
    }

    // MARK: - Letter keys (Apple grid)

    private func keyboard(width: CGFloat) -> some View {
        VStack(spacing: 7) {
            // Row 1: QWERTYUIOP
            HStack(spacing: keySpacing) {
                ForEach(Self.row1, id: \.self) { key in
                    KeyButton(
                        label: model.shiftActive ? key.uppercased() : key,
                        action: { model.typed(key) }
                    )
                }
            }
            .padding(.horizontal, sidePadding)

            // Row 2: ASDFGHJKL
            HStack(spacing: keySpacing) {
                ForEach(Self.row2, id: \.self) { key in
                    KeyButton(
                        label: model.shiftActive ? key.uppercased() : key,
                        action: { model.typed(key) }
                    )
                }
            }
            .padding(.horizontal, sidePadding)

            // Row 3: shift ZXCVBNM delete
            HStack(spacing: keySpacing) {
                SpecialKey(symbol: "shift") {
                    model.toggleShift()
                }
                .frame(width: 56)

                ForEach(Self.row3Letters, id: \.self) { key in
                    KeyButton(
                        label: model.shiftActive ? key.uppercased() : key,
                        action: { model.typed(key) }
                    )
                }

                Button {
                    model.backspace()
                } label: {
                    Image(systemName: "delete.left")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Color(uiColor: .label))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(keyFill)
                }
                .buttonStyle(.plain)
                .frame(width: 66)
            }
            .padding(.horizontal, sidePadding)

            // Bottom row: matches Apple exactly — 123 | AI/mic | mic | space | @ | . | return
            bottomRow(width: width)
        }
    }

    // MARK: - Bottom row — matches Apple exactly:
    // 123 • AI/mic (replaces smiley) • mic • space • @ • . • return

    private func bottomRow(width: CGFloat) -> some View {
        HStack(spacing: keySpacing) {
            SpecialKey(symbol: model.showingNumbers ? "abc" : "textformat.123") {
                model.showingNumbers.toggle()
            }
            .frame(width: 56)

            VoiceKey(model: model)
                .frame(width: 56)

            MicKey(model: model)
                .frame(width: 56)

            Button {
                model.typed(" ")
            } label: {
                Text("space")
                    .font(.system(size: 14))
                    .foregroundStyle(Color(uiColor: .label))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(keyFill)
            }
            .buttonStyle(.plain)

            SymbolKey("@") {
                model.typed("@")
            }
            .frame(width: 46)

            SymbolKey(".") {
                model.typed(".")
            }
            .frame(width: 46)

            Button {
                model.typed("\n")
            } label: {
                Image(systemName: "return")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color(uiColor: .label))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(keyFill)
            }
            .buttonStyle(.plain)
            .frame(width: 80)
        }
        .frame(height: 44)
        .padding(.horizontal, sidePadding)
    }

    private var keyFill: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color(uiColor: .systemGray4))
            .shadow(color: .black.opacity(0.16), radius: 0, x: 0, y: 1)
    }

    private static let row1: [String] = ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"]
    private static let row2: [String] = ["a", "s", "d", "f", "g", "h", "j", "k", "l"]
    private static let row3Letters: [String] = ["z", "x", "c", "v", "b", "n", "m"]
}


// MARK: - Voice / AI key (replaces smiley in bottom row)
// MARK: - Voice / AI key (replaces globe/smiley in bottom row)

/// Short press: draft from screen and insert (agent mode). Long press toggles
/// between AI and dictation so the user can speak a command ("hey reply") that
/// reads the screen and pastes the reply directly — hands-free.
private struct VoiceKey: View {
    @ObservedObject var model: KeyboardViewModel
    @State private var micMode = false

    var body: some View {
        Button {
            if model.isListening {
                DictationSignal.shared.stop?()
            } else {
                model.requestDrafts()
                if model.phase == .idle {
                    model.showBanner("Back Tap to capture your screen, then tap AI or say what you need.")
                }
            }
        } label: {
            Image(systemName: micMode ? (model.isListening ? "mic.slash" : "mic.fill") : "sparkles")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(micMode ? (model.isListening ? Color.red : Color.accentColor) : Color.accentColor)
                        .shadow(color: .black.opacity(0.16), radius: 0, x: 0, y: 1)
                )
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.6)
                .onEnded { _ in
                    micMode.toggle()
                }
        )
    }
}


// MARK: - Mic key (dictation)

private struct MicKey: View {
    @ObservedObject var model: KeyboardViewModel

    var body: some View {
        Button {
            if model.isListening {
                DictationSignal.shared.stop?()
            } else {
                DictationSignal.shared.start?()
            }
        } label: {
            Image(systemName: model.isListening ? "mic.slash" : "mic.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(model.isListening ? Color.red : Color.accentColor)
                        .shadow(color: .black.opacity(0.16), radius: 0, x: 0, y: 1)
                )
        }
        .buttonStyle(.plain)
    }
}


// MARK: - Keys

private struct KeyButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Color(uiColor: .label))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(uiColor: .systemGray6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(Color(uiColor: .separator), lineWidth: 0.5)
                        )
                )
        }
        .buttonStyle(.plain)
    }
}

private struct SymbolKey: View {
    let label: String
    let action: () -> Void

    init(_ label: String, action: @escaping () -> Void) {
        self.label = label
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Color(uiColor: .label))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(uiColor: .systemGray6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(Color(uiColor: .separator), lineWidth: 0.5)
                        )
                )
        }
        .buttonStyle(.plain)
    }
}

private struct SpecialKey: View {
    let symbol: String
    var active: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color(uiColor: .label))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(active ? Color.accentColor.opacity(0.85) : Color(uiColor: .systemGray3))
                        .shadow(color: .black.opacity(0.16), radius: 0, x: 0, y: 1)
                )
        }
        .buttonStyle(.plain)
    }
}

private struct NextKeyboardRow: View {
    @ObservedObject var model: KeyboardViewModel
    let width: CGFloat

    var body: some View {
        HStack {
            Spacer()
            Button {
                model.nextKeyboard?()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "globe")
                        .font(.system(size: 13))
                    Text("Next keyboard")
                        .font(.system(size: 11))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Capsule().fill(Color(uiColor: .systemBackground).opacity(0.9)))
            }
            .buttonStyle(.plain)
            Spacer()
        }
    }
}

// MARK: - Confirmation

private struct ConfirmCard: View {
    let action: SuggestedAction
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: action.kind.symbol)
                    .font(.system(size: 13, weight: .semibold))
                Text(action.label.isEmpty ? "Run this action?" : action.label)
                    .font(.system(size: 13, weight: .semibold))
            }
            if let detail = detailLine {
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", action: onCancel)
                    .font(.system(size: 13, weight: .medium))
                    .buttonStyle(.plain)
                Button("Run", action: onConfirm)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.accentColor))
                    .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground))
                .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        )
    }

    private var detailLine: String? {
        switch action.kind {
        case .createEvent:
            let title = payloadString("title")
            let when = payloadString("when_text")
            return [title, when].compactMap { $0 }.joined(separator: " · ")
        case .sendEmail:
            let to = payloadString("to")
            let subject = payloadString("subject")
            let parts = [to.map { "To \($0)" }, subject].compactMap { $0 }
            return parts.isEmpty ? "This sends an email you cannot unsend." : parts.joined(separator: " · ")
        case .openCalendar:
            return payloadString("when_text")
        default:
            return payloadString("summary") ?? payloadString("text")
        }
    }

    private func payloadString(_ key: String) -> String? {
        guard let value = action.payload[key] else { return nil }
        return String(describing: value)
    }
}

// MARK: - Cross-view signalling

final class DictationSignal {
    static let shared = DictationSignal()
    weak var owner: AnyObject?
    var stop: (() -> Void)?
    var start: (() -> Void)?
}
