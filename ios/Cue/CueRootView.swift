//
//  CueRootView.swift
//  Cue
//
//  Four tabs. Home: status, what is due today, the last screen captured.
//  Connect: the apps Cadence may read and act in. Memory: who the user is and
//  what Cadence remembers. Settings: the keyboard and voice permissions.
//
//  Replies themselves happen inside the keyboard, in the app the user was
//  already in.
//

import SwiftUI
import AVFoundation
import UIKit

struct CueRootView: View {

    @EnvironmentObject private var model: CueAppModel
    @Environment(\.scenePhase) private var scenePhase

    @State private var showSetup = false
    @State private var showStatus = false

    var body: some View {
        TabView {
            page("Cadence") {
                header
                if showStatus {
                    StatusCard()
                }
                if let message = model.message {
                    CueBanner(text: message)
                }
                TodayCard()
                LastCaptureCard()
            }
            .tabItem { Label("Home", systemImage: "house") }

            page("Connect") {
                ConnectCard()
            }
            .tabItem { Label("Connect", systemImage: "link") }

            page("Memory") {
                ProfileCard()
                MemoryCard()
                ContactsToneCard()
            }
            .tabItem { Label("Memory", systemImage: "person.2") }

            page("Settings") {
                SetupCard()
                CaptureGuideCard()
                #if DEBUG && targetEnvironment(simulator)
                ServerCard()
                LocalModelsCard(localModels: model.localModels)
                PreviewCard()
                #endif
                footer
            }
            .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .task {
            await model.start()
            // First launch only. `hasOnboarded` is set by the last page's
            // "Start using Cadence", and by Skip, so this never nags twice.
            if !model.store.hasOnboarded { showSetup = true }
            // Status every 30 seconds, Today every 5 minutes. SwiftUI cancels
            // this loop when the view goes away.
            var tick = 0
            while !Task.isCancelled {
                await model.refreshStatus()
                if tick % 10 == 0, model.proactiveEnabled { await model.loadSuggestions() }
                tick += 1
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.refreshOnForeground() }
        }
        .sheet(isPresented: $showSetup) {
            CueOnboardingView()
                .environmentObject(model)
        }
    }

    /// One scrolling column of cards, the same on every tab.
    private func page<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    content()
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 24)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .scrollDismissesKeyboard(.interactively)
            .refreshable { model.refreshOnForeground() }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Cadence")
                    .font(.largeTitle.bold())
                Text("Replies, without leaving the app you are in.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            statusButton
        }
    }

    /// The whole status in one dot. Tap it to see each check.
    private var statusButton: some View {
        Button {
            withAnimation { showStatus.toggle() }
        } label: {
            HStack(spacing: 6) {
                if let status = model.status {
                    Circle()
                        .fill(CueLightColor.color(status.light))
                        .frame(width: 10, height: 10)
                } else {
                    ProgressView().controlSize(.mini)
                }
                Image(systemName: showStatus ? "info.circle.fill" : "info.circle")
                    .imageScale(.large)
            }
            .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("Status: \(model.status.map { CueLightColor.word($0.light) } ?? "Checking")")
        .accessibilityHint("Shows each check")
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What leaves this phone")
                .font(.caption.weight(.medium))
            Text("Screenshots are read on this phone. Only the recognised text is sent to the Cadence service, which replaces card numbers, one-time codes, passwords and tokens with [card], [code], [password] and [token] before it writes a reply or remembers anything.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button("Show setup again") {
                showSetup = true
            }
            .font(.caption)
            .padding(.top, 4)
        }
        .padding(.top, 8)
    }
}

// MARK: - Status

/// One line per check. Opened from the dot in the Home header; it refreshes on
/// its own, so there is no button to press.
struct StatusCard: View {
    @EnvironmentObject private var model: CueAppModel

    var body: some View {
        CueCard("Status", subtitle: summary) {
            if let status = model.status {
                ForEach(status.checks) { check in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Circle()
                            .fill(CueLightColor.color(check.light))
                            .frame(width: 9, height: 9)
                            .accessibilityLabel(CueLightColor.word(check.light))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(check.title).font(.subheadline.weight(.medium))
                            Text(check.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }

    private var summary: String {
        guard let status = model.status else { return "Checking." }
        return status.light == .ready
            ? "Everything is ready."
            : (status.reason ?? "Something needs your attention.")
    }
}

// MARK: - Today

/// Meetings and mail that need the user, from the connected apps. The keyboard
/// shows the first one in its top bar when it opens.
struct TodayCard: View {
    @EnvironmentObject private var model: CueAppModel

    private var meetings: [Suggestion] { model.suggestions.filter { $0.kind == .meeting } }
    private var mail: [Suggestion] { model.suggestions.filter { $0.kind != .meeting } }

    var body: some View {
        CueCard("Today", subtitle: subtitle) {
            if model.proactiveEnabled {
                group(
                    "Meetings",
                    meetings,
                    empty: model.connectedApps.contains("googlecalendar")
                        ? "No meetings in the next two days."
                        : "Connect Google Calendar to see meetings."
                )
                group(
                    "Needs a reply",
                    mail,
                    empty: model.connectedApps.contains("gmail")
                        ? "Nothing waiting on you."
                        : "Connect Gmail to see mail that needs a reply."
                )
            }
        }
    }

    private var subtitle: String {
        model.proactiveEnabled
            ? "From your connected apps. The next one also shows at the top of the keyboard."
            : "Off. Turn on \"Suggest things before I ask\" in the Memory tab."
    }

    private func group(_ title: String, _ items: [Suggestion], empty: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if items.isEmpty {
                Text(empty)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.subheadline.weight(.medium))
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

// MARK: - Last capture

/// The text Cadence read from the last screenshot. It is here so the user can
/// see exactly what the keyboard will reply to, and throw it away.
struct LastCaptureCard: View {
    @EnvironmentObject private var model: CueAppModel

    var body: some View {
        CueCard("Last capture", subtitle: "The screen text the keyboard will reply to. Cadence uses it for 2 minutes, then ignores it.") {
            if let capture = model.capture {
                TimelineView(.periodic(from: .now, by: 15)) { _ in
                    CueStatusLine(
                        symbol: capture.isFresh ? "checkmark.circle.fill" : "clock",
                        tint: capture.isFresh ? .green : .secondary,
                        text: capture.isFresh
                            ? "Ready. Open the keyboard to see replies."
                            : "Expired. Capture the screen again."
                    )
                }
                Text(capture.text)
                    .font(.footnote)
                    .lineLimit(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(.tertiarySystemGroupedBackground))
                    )
                HStack {
                    Text(details(capture))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Discard", role: .destructive) { model.clearCapture() }
                        .font(.subheadline)
                }
            } else {
                Text("Nothing captured yet. Double tap the back of your phone, or share a screenshot to Cadence.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func details(_ capture: ScreenCapture) -> String {
        let time = capture.createdAt.formatted(date: .omitted, time: .shortened)
        let hidden = capture.redactions.count
        return hidden == 0 ? "Captured at \(time)" : "Captured at \(time). \(hidden) private \(hidden == 1 ? "detail" : "details") hidden."
    }
}

// MARK: - Connect

/// Sign in to the apps Cadence may read and act in. Sign-in happens in the
/// browser; the phone never holds the account token.
struct ConnectCard: View {
    @EnvironmentObject private var model: CueAppModel
    @Environment(\.openURL) private var openURL
    @State private var busy: String?
    @State private var removing: (name: String, toolkit: String)?

    private static let apps: [(name: String, toolkit: String, use: String)] = [
        ("Gmail", "gmail", "Read recent mail, draft and send replies"),
        ("Google Calendar", "googlecalendar", "Meeting reminders, check free time, create events"),
        ("Outlook", "outlook", "Mail and calendar for Microsoft accounts"),
        ("Slack", "slack", "Send a message to a person or channel"),
        ("Notion", "notion", "Save notes, look up pages"),
        ("Google Drive", "googledrive", "Find a file to share"),
        ("Linear", "linear", "Create and look up issues"),
        ("GitHub", "github", "Look up issues and pull requests"),
    ]

    var body: some View {
        CueCard("Connect apps", subtitle: "Cadence can read and act only in the apps you connect here. Anything that sends or changes something waits for your tap in the keyboard.") {
            if let note = model.connectNote {
                CueStatusLine(symbol: "exclamationmark.triangle.fill", tint: .orange, text: note)
            }
            ForEach(Self.apps, id: \.toolkit) { app in
                let connected = model.connectedApps.contains(app.toolkit)
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name).font(.subheadline.weight(.medium))
                        Text(connected ? "Connected" : app.use)
                            .font(.caption)
                            .foregroundStyle(connected ? Color.green : Color.secondary)
                    }
                    Spacer(minLength: 8)
                    if busy == app.toolkit {
                        ProgressView().controlSize(.small)
                    } else if connected {
                        Button("Disconnect", role: .destructive) {
                            removing = (app.name, app.toolkit)
                        }
                        .buttonStyle(.bordered)
                        .disabled(busy != nil)
                    } else {
                        Button("Connect") {
                            busy = app.toolkit
                            Task {
                                if let url = await model.connectURL(for: app.toolkit) {
                                    openURL(url)
                                    await model.waitForConnection(app.toolkit)
                                }
                                busy = nil
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(busy != nil)
                    }
                }
                .frame(minHeight: 44)
            }
            Text("Apps that are not in this list cannot be connected. Cadence still reads them one screen at a time when you capture the screen.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .task { await model.refreshConnections() }
        .confirmationDialog(
            "Disconnect \(removing?.name ?? "")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible
        ) {
            Button("Disconnect", role: .destructive) {
                guard let app = removing else { return }
                busy = app.toolkit
                Task {
                    await model.disconnect(app.toolkit)
                    busy = nil
                }
            }
        } message: {
            Text("Cadence stops reading and acting in this app. You can connect it again at any time.")
        }
    }
}

// MARK: - Memory

/// Who the user is and how Cadence writes by default.
struct ProfileCard: View {
    @EnvironmentObject private var model: CueAppModel
    @State private var sampleVoice = AVSpeechSynthesizer()

    var body: some View {
        CueCard("About you", subtitle: "Cadence writes replies as you, so it needs to know which name in a chat is yours.") {
            TextField("Your name", text: $model.userName)
                .textFieldStyle(.roundedBorder)
                .textContentType(.name)
                .submitLabel(.done)
                .onSubmit { model.saveUserName() }
                .onChange(of: model.userName) { _, _ in model.saveUserName() }

            VStack(alignment: .leading, spacing: 6) {
                Text("Default tone").font(.subheadline.weight(.medium))
                Picker("Default tone", selection: $model.style) {
                    ForEach(Style.allCases, id: \.self) { style in
                        Text(style.label).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: model.style) { _, _ in model.persist() }
                Text(model.style.hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Toggle("Suggest things before I ask", isOn: $model.proactiveEnabled)
                .font(.subheadline)
                .onChange(of: model.proactiveEnabled) { _, on in
                    model.persist()
                    if on { Task { await model.loadSuggestions() } }
                }

            Toggle("Read Speak answers aloud", isOn: $model.speakReplies)
                .font(.subheadline)
                .onChange(of: model.speakReplies) { _, on in
                    model.persist()
                    // Lets Cadence use the Personal Voice made in iOS Settings, if there is one.
                    if on { AVSpeechSynthesizer.requestPersonalVoiceAuthorization { _ in } }
                }
            let voice = CueVoice.best()
            Text(CueVoice.isNatural(voice)
                 ? "Voice: \(voice?.name ?? "system")."
                 : "Voice: \(voice?.name ?? "system"), the basic one, which sounds robotic. For a natural voice, open Settings, Accessibility, Spoken Content (Read & Speak on newer iOS), Voices, English, and download a Premium or Enhanced voice. Cadence then uses it. Your Personal Voice is used first if you made one.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Play a sample") {
                sampleVoice.stopSpeaking(at: .immediate)
                sampleVoice.speak(CueVoice.utterance("You have two meetings today. The first is at ten."))
            }
            .buttonStyle(.bordered)
        }
    }
}

/// What Cadence remembers, shown so the user can check it and remove it. Facts
/// come from "remember that ..." in the keyboard and from this field. Lines
/// about people seen in captured chats are worked out, so they have no delete.
struct MemoryCard: View {
    @EnvironmentObject private var model: CueAppModel
    @State private var draft = ""

    var body: some View {
        CueCard("What Cadence remembers", subtitle: "Used when it writes for you. Say \"remember that...\" with Speak, or add a line here.") {
            HStack(spacing: 8) {
                TextField("Priya is my manager, keep it formal", text: $draft)
                    .textFieldStyle(.roundedBorder)
                Button("Add") {
                    let text = draft
                    draft = ""
                    Task { await model.remember(text) }
                }
                .buttonStyle(.bordered)
                .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let note = model.memoryNote {
                CueStatusLine(symbol: "exclamationmark.triangle.fill", tint: .orange, text: note)
            } else if model.facts.isEmpty {
                Text("Nothing saved yet.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(model.facts) { fact in
                HStack(alignment: .center, spacing: 8) {
                    Text(fact.text)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if fact.source != "contact" {
                        Button {
                            Task { await model.forget(fact) }
                        } label: {
                            Image(systemName: "trash")
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Delete")
                    }
                }
                Divider()
            }
        }
        .task { await model.loadMemory() }
    }
}

// MARK: - Shared card chrome

/// One rounded container, so every section looks like it belongs to the same app.
struct CueCard<Content: View>: View {

    private let title: String
    private let subtitle: String?
    private let content: Content

    init(_ title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
    }
}

/// A status dot plus a sentence. Used by the keyboard and server sections so
/// "is this working?" reads the same way in both places.
struct CueStatusLine: View {
    let symbol: String
    let tint: Color
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .imageScale(.small)
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
