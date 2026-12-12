//
//  KeyboardRootView.swift
//  CueKeyboard
//
//  The whole keyboard, drawn by Cue itself (no keyboard framework).
//
//  Top bar:  +  |  tone  |  mic  |  Speak
//    +      draft a reply from the last screen capture
//    tone   cycles Auto / Formal / Casual / Flirty, and shows the detected app
//    mic    dictation: what you say is typed
//    Speak  the agent: what you say is an instruction it carries out
//
//  Below: letter, number and symbol pages with shift and delete on row 3 and
//  123 | space | return on the bottom row.
//

import SwiftUI

private enum Palette {
    static let board = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.13, alpha: 1) : UIColor(white: 0.93, alpha: 1) })
    static let key = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.36, alpha: 1) : .white })
    static let chip = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.26, alpha: 1) : UIColor(white: 0.94, alpha: 1) })
    static let bar = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.18, alpha: 1) : .white })
    static let ink = Color(uiColor: .label)
}

struct KeyboardRootView: View {

    @ObservedObject var model: KeyboardViewModel
    @State private var showingSymbols = false

    private let sidePadding: CGFloat = 5
    private let keySpacing: CGFloat = 6

    private static let letters: [[String]] = [
        ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
        ["a", "s", "d", "f", "g", "h", "j", "k", "l"],
        ["z", "x", "c", "v", "b", "n", "m"],
    ]
    private static let numbers: [[String]] = [
        ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
        ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""],
        [".", ",", "?", "!", "'"],
    ]
    private static let symbols: [[String]] = [
        ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="],
        ["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"],
        [".", ",", "?", "!", "'"],
    ]

    private var rows: [[String]] {
        guard model.showingNumbers else { return Self.letters }
        return showingSymbols ? Self.symbols : Self.numbers
    }

    private func label(_ key: String) -> String {
        !model.showingNumbers && model.shiftActive ? key.uppercased() : key
    }

    var body: some View {
        VStack(spacing: 0) {
            TopBar(model: model)
                .frame(height: 48)
                .padding(.bottom, 8)

            VStack(spacing: 8) {
                keyRow(rows[0])
                keyRow(rows[1])
                    .padding(.horizontal, model.showingNumbers ? 0 : 18)

                HStack(spacing: keySpacing) {
                    if model.showingNumbers {
                        Key(accessibility: showingSymbols ? "Numbers" : "Symbols") { showingSymbols.toggle() } label: {
                            Text(showingSymbols ? "123" : "#+=").font(.system(size: 15, weight: .medium))
                        }
                        .frame(width: 46)
                    } else {
                        Key(accessibility: "Shift") { model.toggleShift() } label: {
                            Image(systemName: model.shiftActive ? "shift.fill" : "shift")
                                .font(.system(size: 17, weight: .medium))
                        }
                        .frame(width: 46)
                    }

                    keyRow(rows[2], padded: false)

                    Key(accessibility: "Delete") { model.backspace() } label: {
                        Image(systemName: "delete.left").font(.system(size: 18, weight: .medium))
                    }
                    .frame(width: 46)
                }
                .padding(.horizontal, sidePadding)

                HStack(spacing: keySpacing) {
                    Key(accessibility: model.showingNumbers ? "Letters" : "Numbers") {
                        model.showingNumbers.toggle()
                        showingSymbols = false
                    } label: {
                        Text(model.showingNumbers ? "ABC" : "123").font(.system(size: 16, weight: .medium))
                    }
                    .frame(width: 92)

                    Key(accessibility: "Space") { model.typed(" ") } label: { Color.clear }

                    Key(accessibility: "Return") { model.typed("\n") } label: {
                        Image(systemName: "return").font(.system(size: 18, weight: .medium))
                    }
                    .frame(width: 92)
                }
                .padding(.horizontal, sidePadding)
            }
            .frame(maxHeight: .infinity)

            if model.needsInputModeSwitch?() == true {
                NextKeyboardRow(model: model)
                    .frame(height: 30)
            }
        }
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.board)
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
                    .lineLimit(2)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.86)))
                    .padding(.top, 52)
                    .padding(.horizontal, 12)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: model.pendingAction != nil)
        .animation(.easeOut(duration: 0.2), value: model.banner)
    }

    private func keyRow(_ keys: [String], padded: Bool = true) -> some View {
        HStack(spacing: keySpacing) {
            ForEach(keys, id: \.self) { key in
                Key(accessibility: label(key)) { model.typed(key) } label: {
                    Text(label(key)).font(.system(size: 22, weight: .regular))
                }
            }
        }
        .padding(.horizontal, padded ? sidePadding : 0)
    }
}

// MARK: - Top bar

private struct TopBar: View {
    @ObservedObject var model: KeyboardViewModel

    private var dictating: Bool { model.isListening && !model.agentMode }
    private var agentListening: Bool { model.isListening && model.agentMode }

    private var toneLabel: String {
        let tone = model.style.rawValue.capitalized
        guard let app = model.detectedApp, !app.isEmpty else { return tone }
        return "\(tone) · \(app)"
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                model.requestDrafts()
                if model.phase == .idle {
                    model.showBanner("Double-tap the back of your phone to capture the screen first.")
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Palette.chip))
            }
            .accessibilityLabel("Draft from screen capture")

            Button {
                let all = Style.allCases
                let next = all[((all.firstIndex(of: model.style) ?? 0) + 1) % all.count]
                model.select(next)
            } label: {
                HStack(spacing: 5) {
                    Text(toneLabel)
                        .font(.system(size: 15, weight: .medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Capsule().fill(Palette.chip))
            }
            .accessibilityLabel("Tone: \(toneLabel). Tap to change.")

            Spacer(minLength: 0)

            Button {
                if model.isListening {
                    DictationSignal.shared.stop?()
                } else {
                    model.agentMode = false
                    DictationSignal.shared.start?()
                }
            } label: {
                Image(systemName: dictating ? "stop.fill" : "mic")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(dictating ? Color.white : Palette.ink)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(dictating ? Color.red : Palette.chip))
            }
            .disabled(agentListening || model.agentBusy)
            .accessibilityLabel(dictating ? "Stop dictation" : "Dictate")

            Button {
                if model.isListening {
                    DictationSignal.shared.stop?()
                } else {
                    model.agentMode = true
                    DictationSignal.shared.start?()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: agentListening ? "stop.fill" : "waveform")
                        .font(.system(size: 14, weight: .semibold))
                    Text(model.agentBusy ? "Working" : (agentListening ? "Stop" : "Speak"))
                        .font(.system(size: 15, weight: .semibold))
                }
                .foregroundStyle(Color(uiColor: .systemBackground))
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(Capsule().fill(agentListening ? Color.red : Palette.ink))
                .opacity(model.agentBusy ? 0.55 : 1)
            }
            .disabled(dictating || model.agentBusy)
            .accessibilityLabel(agentListening ? "Stop and run" : "Speak an instruction to the agent")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.bar)
    }
}

// MARK: - Keys

/// One key. Every key on the board is the same white tile, as in the system
/// keyboard's light style; only the label and width differ.
private struct Key<Label: View>: View {
    let accessibility: String
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) {
            label()
                .foregroundStyle(Palette.ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Palette.key)
                        .shadow(color: .black.opacity(0.12), radius: 0, x: 0, y: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibility)
    }
}

private struct NextKeyboardRow: View {
    @ObservedObject var model: KeyboardViewModel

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
        action.payload.text(key)
    }
}

// MARK: - Cross-view signalling

final class DictationSignal {
    static let shared = DictationSignal()
    weak var owner: AnyObject?
    var stop: (() -> Void)?
    var start: (() -> Void)?
}
