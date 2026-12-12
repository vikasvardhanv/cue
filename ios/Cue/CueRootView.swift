//
//  CueRootView.swift
//  Cue
//
//  Four tabs. Home: is the keyboard on, what is due, how to capture a screen.
//  Connect: the apps Cue may read and act in. Memory: what it remembers.
//  Settings: server, models, speech, tone.
//
//  Replies themselves happen inside the keyboard, in the app the user was
//  already in.
//

import SwiftUI
import UIKit

struct CueRootView: View {

    @EnvironmentObject private var model: CueAppModel
    @Environment(\.scenePhase) private var scenePhase

    @State private var showSetup = false

    var body: some View {
        TabView {
            page("Cue") {
                header
                if let message = model.message {
                    CueBanner(text: message)
                }
                if model.keyboardStatus == .missing {
                    CueStatusLine(symbol: "exclamationmark.triangle.fill", tint: .orange,
                                  text: "Cue is not in your keyboard list yet. Add it from the Settings tab.")
                }
                TodayCard()
                CaptureCard()
            }
            .tabItem { Label("Home", systemImage: "house") }

            page("Connect") {
                ConnectCard()
            }
            .tabItem { Label("Connect", systemImage: "link") }

            page("Memory") {
                MemoryCard()
                ContactsToneCard()
            }
            .tabItem { Label("Memory", systemImage: "person.2") }

            page("Settings") {
                KeyboardCard()
                ShortcutCard()
                BackTapCard()
                ServerCard()
                LocalModelsCard(localModels: model.localModels)
                SpeechCard()
                StyleCard()
                PreviewCard()
                footer
            }
            .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .task {
            await model.start()
            // First launch only. `hasOnboarded` is set by the last page's
            // "Start using Cue", and by Skip, so this never nags twice.
            if !model.store.hasOnboarded { showSetup = true }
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
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Cue")
                .font(.largeTitle.bold())
            Text("Replies, without leaving the app you are in.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What leaves this phone")
                .font(.caption.weight(.medium))
            Text("Screenshots are read on this phone with Apple's Vision framework. With a server set up, the recognised text is sent and stored there so Cue can remember people, after card numbers, one-time codes, passwords and tokens are replaced with [card], [code], [password] and [token].")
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

// MARK: - Today

/// Meetings and mail that need the user, split into two groups. The keyboard
/// shows the first suggestion when it opens.
struct TodayCard: View {
    @EnvironmentObject private var model: CueAppModel

    private var meetings: [Suggestion] { model.suggestions.filter { $0.kind == .meeting } }
    private var mail: [Suggestion] { model.suggestions.filter { $0.kind != .meeting } }

    var body: some View {
        CueCard("Today", subtitle: "Meetings and mail that need you. Connect apps in the Connect tab to fill this in.") {
            group(
                "Meetings",
                meetings,
                empty: model.connectedApps.contains("googlecalendar")
                    ? "No meetings in the next two days."
                    : "Google Calendar is not connected."
            )
            group(
                "Needs a reply",
                mail,
                empty: model.connectedApps.contains("gmail")
                    ? "Nothing waiting on you."
                    : "Gmail is not connected."
            )
            Button("Refresh") { Task { await model.loadSuggestions() } }
                .font(.subheadline)
        }
    }

    private func group(_ title: String, _ items: [Suggestion], empty: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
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

// MARK: - Connect

/// Sign in to the apps Cue may read and act in. Sign-in happens in the browser;
/// the phone never holds the account token.
struct ConnectCard: View {
    @EnvironmentObject private var model: CueAppModel
    @Environment(\.openURL) private var openURL
    @State private var busy: String?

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
        CueCard("Connect apps", subtitle: "Cue can read and act only in the apps you connect here. Anything that sends or changes something waits for your tap in the keyboard.") {
            if let note = model.connectNote {
                CueStatusLine(symbol: "exclamationmark.triangle.fill", tint: .orange, text: note)
            }
            ForEach(Self.apps, id: \.toolkit) { app in
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name).font(.subheadline.weight(.medium))
                        Text(app.use).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if model.connectedApps.contains(app.toolkit) {
                        Text("Connected")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.green)
                    } else {
                        Button(busy == app.toolkit ? "Waiting" : "Connect") {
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
            Text("Apps that are not in this list cannot be connected. Cue still reads them one screen at a time when you Back Tap.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .task { await model.refreshConnections() }
    }
}

// MARK: - Memory

/// What Cue remembers, shown so the user can check it. Facts come from
/// "remember that ..." in the keyboard, from this field, and from the people
/// seen in captured chats.
struct MemoryCard: View {
    @EnvironmentObject private var model: CueAppModel
    @State private var draft = ""

    var body: some View {
        CueCard("What Cue remembers", subtitle: "Used when it writes for you. Say \"remember that...\" with Speak, or add a line here.") {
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
                Text(fact.text)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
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
