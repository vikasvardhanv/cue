//
//  CueRootView.swift
//  Cue
//
//  The app is a setup guide, not a second product. It exists to answer three
//  questions in order:
//
//      1. Is the keyboard switched on?
//      2. Can it reach a server?
//      3. Does that server actually produce a usable reply?
//
//  Everything after that happens inside the keyboard, in the app the user was
//  already in.
//

import SwiftUI
import UIKit

struct CueRootView: View {

    @EnvironmentObject private var model: CueAppModel
    @Environment(\.scenePhase) private var scenePhase

    @State private var showSetup = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if let message = model.message {
                        CueBanner(text: message)
                    }
                    KeyboardCard()
                    SpeechCard()
                    LocalModelsCard(localModels: model.localModels)
                    ServerCard()
                    StyleCard()
                    ContactsToneCard()
                    PreviewCard()
                    CaptureCard()
                    BackTapCard()
                    footer
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 24)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Cue")
            .navigationBarTitleDisplayMode(.inline)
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

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Cue")
                .font(.largeTitle.bold())
            Text("Replies, without leaving the app you are in.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text("Back Tap the screen, then type with the Cue keyboard. Three tones, one tap each. Nothing is archived: the last capture is overwritten every time and ignored after two minutes.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Cue stores nothing on a server it does not have to.")
                .font(.caption.weight(.medium))
            Text("Screenshots are read on this phone with Apple's Vision framework. Only the recognised text is sent, after card numbers, one-time codes, passwords and tokens are replaced with [card], [code], [password] and [token].")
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
