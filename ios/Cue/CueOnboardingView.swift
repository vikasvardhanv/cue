//
//  CueOnboardingView.swift
//  Cue
//
//  First launch. Three steps, in the order they block the user:
//
//      1. Add the keyboard and turn on Full Access (iOS owns that screen).
//      2. Allow the microphone and speech recognition.
//      3. Learn how to capture what is on screen.
//
//  The same checks are on the Settings tab. Onboarding walks through them once.
//

import SwiftUI
import UIKit

struct CueOnboardingView: View {

    @EnvironmentObject private var model: CueAppModel
    @Environment(\.dismiss) private var dismiss

    @State private var page = 0

    private let pageCount = 3

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TabView(selection: $page) {
                    keyboardStep.tag(0)
                    voiceStep.tag(1)
                    captureStep.tag(2)
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
                .indexViewStyle(.page(backgroundDisplayMode: .interactive))

                bottomBar
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Set up Cadence")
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
            detail: "Cadence works inside the keyboard, and only you can add a keyboard in iOS."
        ) {
            VStack(alignment: .leading, spacing: 14) {
                KeyboardSetupRows()
                Button {
                    model.openSystemSettings()
                } label: {
                    Text("Open Settings").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Text("Full Access lets the keyboard reach the Cadence service and the microphone. Without it the keyboard still types, but cannot write replies.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var voiceStep: some View {
        step(
            number: 2,
            title: "Allow your voice",
            detail: "Speak and dictation need the microphone and speech recognition. The keyboard cannot ask for them, so Cadence asks here."
        ) {
            VStack(alignment: .leading, spacing: 14) {
                VoiceSetupRows()
            }
        }
    }

    private var captureStep: some View {
        step(
            number: 3,
            title: "Capture what is on screen",
            detail: "There are two ways. The first needs no setup."
        ) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Share a screenshot")
                        .font(.subheadline.weight(.semibold))
                    Text("Take a screenshot, tap its thumbnail, tap **Share**, then **Cadence**. Go back to the chat and open the keyboard.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text("Double tap the back of your phone")
                        .font(.subheadline.weight(.semibold))
                    Text("Takes a minute to set up, then needs no screenshot by hand. The steps are on the Settings tab.")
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
                Text(page == pageCount - 1 ? "Start using Cadence" : "Next")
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
}
