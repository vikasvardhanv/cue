//
//  CueOnboardingView.swift
//  Cue
//
//  First launch. Four steps, one idea each, in the order they actually block
//  the user:
//
//      1. Switch the keyboard on (iOS owns this screen, not us).
//      2. Make sure there is a model to draft with.
//      3. Point at the server if they have one — optional.
//      4. Learn how to capture what is on screen.
//
//  Everything here is repeated in the main screen's cards. Onboarding exists to
//  get someone through the four steps once without hunting, not to hide settings.
//

import SwiftUI
import UIKit

struct CueOnboardingView: View {

    @EnvironmentObject private var model: CueAppModel
    @Environment(\.dismiss) private var dismiss

    @State private var page = 0

    private let pageCount = 4

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TabView(selection: $page) {
                    keyboardStep.tag(0)
                    modelStep.tag(1)
                    serverStep.tag(2)
                    captureStep.tag(3)
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
                .indexViewStyle(.page(backgroundDisplayMode: .interactive))

                bottomBar
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Set up Cue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Skip") { finish() }
                }
            }
        }
    }

    // MARK: - Steps

    private var keyboardStep: some View {
        step(
            number: 1,
            title: "Turn the keyboard on",
            detail: "Cue lives in the keyboard, so iOS has to add it. This is the only step Cue cannot do for you."
        ) {
            VStack(alignment: .leading, spacing: 14) {
                Button {
                    openSettings()
                } label: {
                    Label("Open Settings", systemImage: "arrow.up.forward.app")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                instructionRow(
                    "1",
                    "General → Keyboard → Keyboards → **Add New Keyboard** → **Cue**."
                )
                instructionRow(
                    "2",
                    "Tap **Cue** in the keyboard list and turn on **Allow Full Access**."
                )

                Text("Without Full Access the keyboard cannot reach the network or the microphone. It still works for typing — it just cannot draft.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var modelStep: some View {
        step(
            number: 2,
            title: "Check the model",
            detail: "Cue drafts with a model. There are two, and you only need one working."
        ) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("On this phone", systemImage: "iphone")
                        .font(.subheadline.weight(.semibold))
                    CueStatusLine(
                        symbol: onDeviceOnline ? "checkmark.circle.fill" : "circle.dashed",
                        tint: onDeviceOnline ? .green : .secondary,
                        text: onDeviceSummary
                    )
                    if !onDeviceOnline {
                        Button {
                            openSettings()
                        } label: {
                            Text("Open Settings")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Label("Your server", systemImage: "desktopcomputer")
                        .font(.subheadline.weight(.semibold))
                    Text("Optional. A server adds a stronger model and reading screenshots. If you are not running one, skip this — the phone can draft on its own once Apple Intelligence is on.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var serverStep: some View {
        step(
            number: 3,
            title: "Connect your server",
            detail: "Skip this unless your Mac is running Cue's server on the same Wi-Fi."
        ) {
            VStack(alignment: .leading, spacing: 14) {
                TextField(CueStore.defaultServerURL, text: $model.serverURLString)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .onSubmit { Task { await model.checkServer() } }

                HStack(spacing: 12) {
                    Button {
                        Task { await model.checkServer() }
                    } label: {
                        if case .checking = model.connection {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Check server")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(!model.serverURLIsValid)

                    Spacer(minLength: 0)
                    serverStatus
                }

                Text("Use your Mac's `.local` name, not `localhost` — `localhost` is the phone itself. The phone and the Mac have to be on the same Wi-Fi, and iOS will ask for local-network permission the first time. Tap **Allow**.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var captureStep: some View {
        step(
            number: 4,
            title: "Capture what is on screen",
            detail: "There are two ways. The first needs no setup at all."
        ) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Easiest — the Share sheet")
                        .font(.subheadline.weight(.semibold))
                    Text("Take a screenshot, tap the little thumbnail, tap **Share**, then **Cue**. Cue reads the text and drafts replies. No shortcut needed.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text("Faster — Back Tap")
                        .font(.subheadline.weight(.semibold))
                    Text("In Shortcuts, build a shortcut that runs **Take Screenshot** and then **Capture Screen with Cue**, and wire it to **Back Tap**. Double-tap the back of your phone and the drafts are there.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("You do **not** need to turn on *Save to Recents*. Cue runs before the screenshot is discarded.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        HStack(spacing: 12) {
            if page > 0 {
                Button("Back") {
                    withAnimation { page -= 1 }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }

            Button {
                if page == pageCount - 1 {
                    finish()
                } else {
                    withAnimation { page += 1 }
                }
            } label: {
                Text(page == pageCount - 1 ? "Start using Cue" : "Next")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func finish() {
        model.persist()
        model.store.hasOnboarded = true
        dismiss()
    }

    // MARK: - Pieces

    /// One page: a number, a title, a one-line reason, then the step's controls.
    private func step<Content: View>(
        number: Int,
        title: String,
        detail: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Text("\(number)")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.accentColor))

                    Text(title)
                        .font(.title2.bold())
                }

                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 32)
        }
    }

    private func instructionRow(_ number: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(number)
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 16, alignment: .trailing)
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var serverStatus: some View {
        switch model.connection {
        case .unknown:
            CueStatusLine(symbol: "circle.dashed", tint: .secondary, text: "Not checked")
        case .checking:
            CueStatusLine(symbol: "clock", tint: .secondary, text: "Checking…")
        case .online:
            CueStatusLine(symbol: "circle.fill", tint: .green, text: "Online")
        case .offline(let reason):
            CueStatusLine(symbol: "circle.fill", tint: .orange, text: reason)
        }
    }

    // MARK: - Model state

    private var onDeviceOnline: Bool {
        OnDeviceDrafter.availabilityDescription == nil
    }

    private var onDeviceSummary: String {
        if let reason = OnDeviceDrafter.availabilityDescription {
            return "Not ready — \(reason). You can still use a server."
        }
        return "Ready. Cue can draft replies with no network and no server."
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
