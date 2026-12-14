//
//  KeyboardRootView.swift
//  CueKeyboard
//
//  The whole keyboard, drawn by Cue itself (no keyboard framework).
//
//  Top bar:  tone  |  insight  |  Speak
//    tone     cycles Auto / Formal / Casual / Flirty, and shows the detected app
//    insight  one or two lines about this screen, from the last capture
//    Speak    the agent: what you say is an instruction it carries out
//
//  Below: the system keyboard's layout and colours (letter, number and symbol
//  pages; shift and delete on row 3; 123 | space | return on the bottom row).
//

import SwiftUI

// The system keyboard's own colours, light and dark: letter keys one shade,
// function keys (shift, delete, 123, return) a second one.
private enum Palette {
    private static func dyn(_ light: UIColor, _ dark: UIColor) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
    static let board = dyn(UIColor(red: 0.82, green: 0.83, blue: 0.85, alpha: 1), UIColor(white: 0.17, alpha: 1))
    static let key = dyn(.white, UIColor(white: 0.42, alpha: 1))
    static let functionKey = dyn(UIColor(red: 0.67, green: 0.69, blue: 0.73, alpha: 1), UIColor(white: 0.27, alpha: 1))
    static let chip = dyn(.white, UIColor(white: 0.27, alpha: 1))
    static let ink = Color(uiColor: .label)
}

struct KeyboardRootView: View {

    @ObservedObject var model: KeyboardViewModel
    @State private var showingSymbols = false

    private let sidePadding: CGFloat = 3
    private let keySpacing: CGFloat = 6
    private let functionWidth: CGFloat = 44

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
                .padding(.bottom, 6)

            VStack(spacing: 11) {
                keyRow(rows[0])
                keyRow(rows[1])
                    .padding(.horizontal, model.showingNumbers ? 0 : 19)

                HStack(spacing: 0) {
                    if model.showingNumbers {
                        Key(accessibility: showingSymbols ? "Numbers" : "Symbols", function: true) { showingSymbols.toggle() } label: {
                            Text(showingSymbols ? "123" : "#+=").font(.system(size: 16))
                        }
                        .frame(width: functionWidth)
                    } else {
                        Key(accessibility: "Shift", function: !model.shiftActive) { model.toggleShift() } label: {
                            Image(systemName: model.shiftActive ? "shift.fill" : "shift")
                                .font(.system(size: 18))
                        }
                        .frame(width: functionWidth)
                    }

                    keyRow(rows[2], padded: false)
                        .padding(.horizontal, 13)

                    DeleteKey { model.backspace() }
                        .frame(width: functionWidth)
                }
                .padding(.horizontal, sidePadding)

                HStack(spacing: keySpacing) {
                    Key(accessibility: model.showingNumbers ? "Letters" : "Numbers", function: true) {
                        model.showingNumbers.toggle()
                        showingSymbols = false
                    } label: {
                        Text(model.showingNumbers ? "ABC" : "123").font(.system(size: 16))
                    }
                    .frame(width: 90)

                    Key(accessibility: "Space") { model.typed(" ") } label: { Color.clear }

                    returnKey.frame(width: 90)
                }
                .padding(.horizontal, sidePadding)
            }
            .frame(maxHeight: .infinity)
            .overlay {
                // The bar holds two lines. A longer answer takes the key area
                // until the user wants the keys back.
                if model.showingAnswer, let answer = model.insight {
                    VStack(alignment: .leading, spacing: 8) {
                        ScrollView {
                            Text(answer)
                                .font(.system(size: 16))
                                .foregroundStyle(Palette.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Button("Back to keys") { model.showingAnswer = false }
                            .font(.system(size: 15, weight: .medium))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Palette.key))
                            .foregroundStyle(Palette.ink)
                    }
                    .padding(12)
                    .background(Palette.board)
                }
            }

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

    /// "return" in grey, or the field's own action ("send", "search", "go") in
    /// blue, as the system keyboard shows it.
    @ViewBuilder private var returnKey: some View {
        let title = model.returnKeyLabel?() ?? "return"
        Key(accessibility: title.capitalized, function: true, tint: title == "return" ? nil : .blue) { model.typed("\n") } label: {
            Text(title).font(.system(size: 16))
        }
    }

    private func keyRow(_ keys: [String], padded: Bool = true) -> some View {
        HStack(spacing: keySpacing) {
            ForEach(keys, id: \.self) { key in
                Key(accessibility: label(key)) { model.typed(key) } label: {
                    Text(label(key)).font(.system(size: 24, weight: .regular))
                }
            }
        }
        .padding(.horizontal, padded ? sidePadding : 0)
    }
}

// MARK: - Top bar

private struct TopBar: View {
    @ObservedObject var model: KeyboardViewModel

    private var agentListening: Bool { model.isListening }

    /// What the strip between the tone pill and Speak shows: the live
    /// transcript while listening, progress while working, else the insight
    /// for this screen.
    private var insightLine: String {
        if model.isListening { return model.liveTranscript.isEmpty ? "Listening" : model.liveTranscript }
        if model.agentBusy { return "Working on it" }
        if model.phase == .loading { return "Reading the screen" }
        if let status = model.status, status.light == .down, let reason = status.reason { return reason }
        if let problem = model.problem { return problem }
        return model.insight ?? "Double-tap the back of the phone to read this screen."
    }

    /// Red text when Speak is down, so the reason reads as a problem and not as a tip.
    private var insightIsProblem: Bool {
        if model.isListening || model.agentBusy { return false }
        if model.status?.light == .down { return true }
        return model.problem != nil
    }

    private var speakLight: CueLight { model.status?.light ?? .ready }

    private var toneLabel: String {
        let tone = model.style.rawValue.capitalized
        guard let app = model.detectedApp, !app.isEmpty else { return tone }
        return "\(tone) · \(app)"
    }

    var body: some View {
        HStack(spacing: 8) {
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

            Text(insightLine)
                .font(.system(size: 13))
                .foregroundStyle(insightIsProblem ? Color.red : (model.insight == nil && !model.isListening ? Color.secondary : Palette.ink))
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { if model.insight != nil { model.showingAnswer.toggle() } }
                .accessibilityLabel("Insight: \(insightLine)")
                .accessibilityHint("Shows the full text")

            Button {
                if model.isListening {
                    DictationSignal.shared.stop?()
                } else if model.status?.light == .down {
                    // Not worth opening the mic: say what is wrong instead.
                    model.showSpeakProblem()
                } else {
                    model.agentMode = true
                    DictationSignal.shared.start?()
                }
            } label: {
                HStack(spacing: 6) {
                    // The light: green ready, yellow limited, red not working.
                    if !agentListening && !model.agentBusy {
                        Circle()
                            .fill(CueLightColor.color(speakLight))
                            .frame(width: 8, height: 8)
                    }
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
            .disabled(model.agentBusy)
            .accessibilityLabel(agentListening ? "Stop and run" : "Speak an instruction to the agent. Status: \(CueLightColor.word(speakLight))")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Keys

/// One key, shaped and coloured like the system keyboard's: 5 pt corners, a
/// 1 pt shadow under it, and the letter and function shades swapped while pressed.
private struct Key<Label: View>: View {
    let accessibility: String
    var function = false
    var tint: Color?
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action, label: label)
            .buttonStyle(KeyStyle(function: function, tint: tint))
            .accessibilityLabel(accessibility)
    }
}

private struct KeyStyle: ButtonStyle {
    let function: Bool
    let tint: Color?

    func makeBody(configuration: Configuration) -> some View {
        let fill = tint ?? (function != configuration.isPressed ? Palette.functionKey : Palette.key)
        configuration.label
            .foregroundStyle(tint == nil ? Palette.ink : Color.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(fill)
                    .shadow(color: .black.opacity(0.35), radius: 0, x: 0, y: 1)
            )
            .opacity(tint != nil && configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

/// Delete removes one character on touch and keeps removing while held.
private struct DeleteKey: View {
    let action: () -> Void
    @State private var pressed = false
    @State private var timer: Timer?

    var body: some View {
        Image(systemName: pressed ? "delete.left.fill" : "delete.left")
            .font(.system(size: 19))
            .foregroundStyle(Palette.ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(pressed ? Palette.key : Palette.functionKey)
                    .shadow(color: .black.opacity(0.35), radius: 0, x: 0, y: 1)
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !pressed else { return }
                        pressed = true
                        action()
                        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { _ in
                            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in action() }
                        }
                    }
                    .onEnded { _ in
                        pressed = false
                        timer?.invalidate()
                        timer = nil
                    }
            )
            .accessibilityLabel("Delete")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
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
