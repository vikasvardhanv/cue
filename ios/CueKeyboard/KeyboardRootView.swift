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
                // Input bar: drafted text on left, AI/mic button on right.
                InputBar(model: model)
                    .frame(height: 44)

                // Tone chips: Formal / Casual / Flirty — one tap switches style.
                StyleStrip(model: model)
                    .frame(height: 26)

                // Three reply variant chips so the user can see what was drafted
                // and pick a tone without digging through menus.
                SuggestionBar(model: model)
                    .frame(height: 72)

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
        let rows = model.showingNumbers ? Self.numberRows : Self.letterRows
        return VStack(spacing: 7) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: keySpacing) {
                    ForEach(row, id: \.self) { key in
                        KeyButton(
                            label: model.shiftActive ? key.uppercased() : key,
                            action: { model.typed(key) }
                        )
                    }
                }
                .padding(.horizontal, sidePadding)
            }

            bottomRow(width: width)
        }
    }

    // MARK: - Bottom row — matches Apple exactly:
    // 123 • globe/AI • mic • space • @ • . • return

    private func bottomRow(width: CGFloat) -> some View {
        HStack(spacing: keySpacing) {
            SpecialKey(symbol: model.showingNumbers ? "abc" : "textformat.123") {
                model.showingNumbers.toggle()
            }
            .frame(width: 46)

            VoiceKey(model: model)
                .frame(width: 46)

            MicKey(model: model)
                .frame(width: 46)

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
            .frame(width: 62)

            SymbolKey("delete.left") {
                model.backspace()
            }
            .frame(width: 56)
        }
        .frame(height: 44)
        .padding(.horizontal, sidePadding)
    }

    private var keyFill: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color(uiColor: .systemGray4))
            .shadow(color: .black.opacity(0.16), radius: 0, x: 0, y: 1)
    }

    private static let letterRows: [[String]] = [
        ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
        ["a", "s", "d", "f", "g", "h", "j", "k", "l"],
        ["z", "x", "c", "v", "b", "n", "m"],
    ]

    private static let numberRows: [[String]] = [
        ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
        ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""],
        [".", ",", "?", "!", "'"],
    ]
}


// MARK: - Input bar (drafted text + AI/mic)

/// Clean input bar at the top: the drafted text on the left, the AI/mic button
/// on the right. Fully opaque — no blur, no transparency.
private struct InputBar: View {
    @ObservedObject var model: KeyboardViewModel

    var body: some View {
        HStack(spacing: 8) {
            Text(model.insertedText.isEmpty ? " " : model.insertedText)
                .font(.system(size: 14))
                .foregroundStyle(Color(uiColor: .label))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 10)

            VoiceKey(model: model)
                .frame(width: 36, height: 34)
                .padding(.trailing, 8)
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(uiColor: .systemBackground))
        )
        .padding(.horizontal, 8)
    }
}


// MARK: - Style strip (tone chips)

private struct StyleStrip: View {
    @ObservedObject var model: KeyboardViewModel

    var body: some View {
        HStack(spacing: 6) {
            ForEach([Style.auto, .formal, .casual, .flirty], id: \.self) { style in
                Button {
                    model.select(style)
                } label: {
                    Text(style == .auto ? "Auto" : style.label)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(model.style == style ? Color.white : Color.secondary)
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .background(
                            Capsule().fill(
                                model.style == style
                                    ? Color.accentColor
                                    : Color(uiColor: .systemBackground).opacity(0.85)
                            )
                        )
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 0)

            if let capture = model.capture, capture.isFresh {
                Text(capture.redactions.isEmpty ? "Screen read" : "\(capture.redactions.count) hidden")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .padding(.trailing, 6)
            }
        }
        .padding(.horizontal, 8)
    }
}


// MARK: - Suggestion bar (three reply variants)

/// Shows the three drafted reply variants as chips so the user can see what was
/// auto-inserted and switch tone if they want.
private struct SuggestionBar: View {
    @ObservedObject var model: KeyboardViewModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                switch model.phase {
                case .idle:
                    IdleChip()

                case .loading:
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Reading your screen…")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 42)
                    .background(cardBackground)

                case .ready:
                    ForEach(model.variants) { variant in
                        VariantCard(variant: variant) {
                            model.use(variant)
                        }
                    }
                    if model.suggestedAction.isActionable {
                        ActionChip(action: model.suggestedAction) {
                            model.tappedAction(model.suggestedAction)
                        }
                    }

                case .failed(let message):
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 12))
                        Text(message)
                            .font(.system(size: 12))
                            .lineLimit(2)
                        Button("Retry") { model.requestDrafts() }
                            .font(.system(size: 12, weight: .semibold))
                            .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 42)
                    .background(cardBackground)
                }
            }
            .padding(.horizontal, 8)
        }
        .background(Color(uiColor: .systemBackground))
        .scrollClipDisabled(false)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(uiColor: .systemBackground))
    }
}

private struct IdleChip: View {
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "hand.tap")
                .font(.system(size: 12, weight: .medium))
            Text("Back Tap to read this screen")
                .font(.system(size: 12))
            Text("Cue")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 42)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(uiColor: .systemBackground).opacity(0.9))
        )
    }
}

private struct VariantCard: View {
    let variant: Variant
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(variant.style.label.uppercased())
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(tint)
                Text(variant.text)
                    .font(.system(size: 13))
                    .foregroundStyle(Color(uiColor: .label))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .frame(width: 232, alignment: .leading)
            .frame(maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(uiColor: .systemBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(tint, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
    }

    private var tint: Color {
        switch variant.style {
        case .formal: return .blue
        case .casual: return .green
        case .flirty: return .pink
        case .auto: return .purple
        }
    }
}

private struct ActionChip: View {
    let action: SuggestedAction
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                Image(systemName: action.kind.symbol)
                    .font(.system(size: 12, weight: .medium))
                Text(action.label)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(height: 42)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.accentColor)
            )
        }
        .buttonStyle(.plain)
    }
}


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
