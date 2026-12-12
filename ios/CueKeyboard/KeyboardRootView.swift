//
//  KeyboardRootView.swift
//  CueKeyboard
//
//  The whole keyboard: a custom top bar (mic = agent that does things for the
//  user) sitting above an Apple-matching key grid.
//
//  Top bar: one mic key. Short press captures the screen and drafts a reply.
//  Long press toggles dictation. Spoken commands ("hey reply", "gmail", "help")
//  read the screen and act — the reply is applied by the agent, not typed by
//  the user. The user never has to switch apps to get things done.
//
//  Below: Apple-matching QWERTY grid with shift/delete on row 3 and
//  123 | mic | space | @ | . | return on the bottom row.
//

import SwiftUI

struct KeyboardRootView: View {

    @ObservedObject var model: KeyboardViewModel

    private let sidePadding: CGFloat = 5
    private let keySpacing: CGFloat = 6

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                // MARK: - Top bar — mic agent (does things for the user)
                TopBar(model: model)
                    .frame(height: 44)

                // MARK: - Letter keys (Apple grid)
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

                    // Bottom row: 123 | mic | space | @ | . | return
                    HStack(spacing: keySpacing) {
                        SpecialKey(symbol: model.showingNumbers ? "abc" : "textformat.123") {
                            model.showingNumbers.toggle()
                        }
                        .frame(width: 56)

                        VoiceKey(model: model)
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

    private static let row1: [String] = ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"]
    private static let row2: [String] = ["a", "s", "d", "f", "g", "h", "j", "k", "l"]
    private static let row3Letters: [String] = ["z", "x", "c", "v", "b", "n", "m"]

    private var keyFill: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color(uiColor: .systemGray4))
            .shadow(color: .black.opacity(0.16), radius: 0, x: 0, y: 1)
    }
}


// MARK: - Top bar — mic agent

/// One mic key in a rounded bar. Short press = capture screen + draft reply.
/// Long press = toggle dictation. Spoken commands are handled by the agent and
/// applied directly — nothing is inserted into the text field by the user.
private struct TopBar: View {
    @ObservedObject var model: KeyboardViewModel
    @State private var micMode = false

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)

            Button {
                if model.isListening {
                    DictationSignal.shared.stop?()
                } else {
                    model.requestDrafts()
                    if model.phase == .idle {
                        model.showBanner("Back Tap to capture your screen, then tap mic or say what you need.")
                    }
                }
            } label: {
                Image(systemName: micMode ? (model.isListening ? "mic.slash" : "mic.fill") : "sparkles")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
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

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(uiColor: .systemBackground))
                .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
        )
        .padding(.horizontal, 12)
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

private struct VoiceKey: View {
    @ObservedObject var model: KeyboardViewModel
    @State private var micMode = false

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
