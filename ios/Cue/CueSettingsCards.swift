//
//  CueSettingsCards.swift
//  Cue
//
//  Each card answers one question. They are separate views rather than computed
//  properties so a failing section cannot take the whole screen down, and so the
//  file that defines them stays readable.
//

import SwiftUI
import UIKit
import Contacts

// MARK: - Keyboard

struct KeyboardCard: View {

    @EnvironmentObject private var model: CueAppModel

    var body: some View {
        CueCard("Keyboard", subtitle: "iOS only lets a keyboard be added from Settings. Cue cannot do this step for you.") {
            status
            fullAccessStatus
            Button {
                guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                UIApplication.shared.open(url)
            } label: {
                Label("Open Settings", systemImage: "arrow.up.forward.app")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            Text("Settings → General → Keyboard → Keyboards → Add New Keyboard → Cue. Then tap Cue and turn on **Allow Full Access** — without it the keyboard cannot reach the network or the microphone.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The keyboard reports Full Access when it opens. Without it Cue cannot
    /// reach the server, the microphone or the screenshot.
    @ViewBuilder
    private var fullAccessStatus: some View {
        switch model.store.keyboardFullAccess {
        case .some(true):
            CueStatusLine(symbol: "checkmark.seal.fill", tint: .green,
                          text: "Full Access is on.")
        case .some(false):
            CueStatusLine(symbol: "exclamationmark.triangle.fill", tint: .orange,
                          text: "Full Access is off. Turn it on for Cue: Settings → General → Keyboard → Keyboards → Cue → Allow Full Access.")
        case .none:
            CueStatusLine(symbol: "questionmark.circle", tint: .secondary,
                          text: "Full Access not checked yet. Switch to Cue in any text field once.")
        }
    }

    @ViewBuilder
    private var status: some View {
        switch model.keyboardStatus {
        case .enabled:
            CueStatusLine(symbol: "checkmark.seal.fill", tint: .green,
                          text: "Cue is in your keyboard list.")
        case .missing:
            CueStatusLine(symbol: "exclamationmark.triangle.fill", tint: .orange,
                          text: "Cue is not in your keyboard list yet.")
        case .unknown:
            CueStatusLine(symbol: "questionmark.circle", tint: .secondary,
                          text: "iOS does not report the keyboard list to apps, so check Settings to be sure.")
        }
        }
    }

    // MARK: - Microphone & dictation

    /// Speech Recognition and microphone are system permissions that a keyboard
    /// extension cannot request on its own. This card reports the status and
    /// sends the user to system Settings where they can actually grant them.
    struct SpeechCard: View {

        @EnvironmentObject private var model: CueAppModel

        var body: some View {
            CueCard("Microphone & dictation",
                    subtitle: "Tap the mic key inside the keyboard to write what you say straight into the text field.") {
                status
                HStack(spacing: 10) {
                    if model.speechRecognitionAuthorized {
                        Button {
                            model.openSystemSettings()
                        } label: {
                            Label("Open Settings", systemImage: "arrow.up.forward.app")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    } else {
                        Button {
                            model.requestSpeechAuthorization()
                        } label: {
                            Label("Grant permission", systemImage: "mic.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }

                    Button {
                        model.refreshSpeechStatus()
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Text("Cue needs two things: (1) **Allow Full Access** for the keyboard — Settings → General → Keyboard → Keyboards → Cue → Allow Full Access, and (2) **Speech Recognition** — Settings → Privacy & Security → Speech Recognition → Cue. Audio is processed on-device with SFSpeechRecognizer; nothing is recorded or sent anywhere.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        @ViewBuilder
        private var status: some View {
            if model.speechRecognitionAuthorized {
                CueStatusLine(symbol: "checkmark.seal.fill", tint: .green,
                              text: "Speech recognition is allowed — the mic key is ready.")
            } else {
                CueStatusLine(symbol: "mic.slash", tint: .orange,
                              text: "Speech recognition is not allowed yet. Tap Open Settings to grant it.")
            }
        }
    }

    // MARK: - Server

struct ServerCard: View {

    @EnvironmentObject private var model: CueAppModel

    var body: some View {
        CueCard("Server", subtitle: "Where the drafts come from. Leave the default if your Mac is running the server on the same Wi-Fi.") {
            TextField(prefilledPlaceholder, text: $model.serverURLString)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .onSubmit { Task { await model.checkServer() } }

            SecureField("Access key (only if your server sets one)", text: $model.apiKey)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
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

                connection
            }

            capabilities

            Text("On a real iPhone this is your Mac's address, not `localhost` — the phone and the Mac must be on the same Wi-Fi. The default uses your Mac's `.local` name, so it keeps working when the router hands out a new IP. The first time the phone reaches it, iOS asks for local-network permission; tap **Allow**.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var prefilledPlaceholder: String {
        #if targetEnvironment(simulator)
        return "http://localhost:8000"
        #else
        return CueStore.defaultServerURL
        #endif
    }

    @ViewBuilder
    private var connection: some View {
        switch model.connection {
        case .unknown:
            CueStatusLine(symbol: "circle.dashed", tint: .secondary, text: "Not checked")
        case .checking:
            CueStatusLine(symbol: "clock", tint: .secondary, text: "Checking…")
        case .online:
            CueStatusLine(symbol: "circle.fill", tint: .green, text: "Online")
        case .offline(let reason):
            CueStatusLine(symbol: "circle.fill", tint: .red, text: reason)
        }
    }

    @ViewBuilder
    private var capabilities: some View {
        if let caps = model.capabilities {
            VStack(alignment: .leading, spacing: 4) {
                let modelText = caps.model.isEmpty ? "" : " · model \(caps.model)"
                Text("Protocol v\(caps.protocolVersion) · engine \(caps.engine)\(modelText)")
                Text("Vision \(caps.vision ? "on" : "off") · voice \(caps.voice ? "on" : "off") · memory \(caps.memory) · auth \(caps.authRequired ? "required" : "off")")
            }
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Style

struct StyleCard: View {

    @EnvironmentObject private var model: CueAppModel

    var body: some View {
        CueCard("Default tone", subtitle: "The keyboard starts on this. You can still switch tone per message.") {
            Picker("Tone", selection: $model.style) {
                ForEach(Style.allCases) { style in
                    Text(style.label).tag(style)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: model.style) { _, _ in
                model.persist()
            }

            Text(model.style.hint)
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle(isOn: $model.proactiveEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Suggest things before I ask")
                    Text("Uses your Mail and Calendar hints to offer a reminder or a reply.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .onChange(of: model.proactiveEnabled) { _, _ in
                model.persist()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("App hint")
                    .font(.subheadline.weight(.medium))
                TextField("e.g. Gmail, Slack, Messages", text: $model.appHint)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .onSubmit { model.persist() }
                Text("iOS never tells a keyboard which app it is in. This label nudges the tone and only affects wording, never permissions.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Tones per contact

/// Saves a tone against a person from Contacts. The keyboard cannot read the
/// Contacts database itself, so the app writes the name→tone map into the App
/// Group and the keyboard matches the name against the text already on screen.
struct ContactsToneCard: View {

    @EnvironmentObject private var model: CueAppModel

    @State private var showingPicker = false
    @State private var saved: [(name: String, style: Style)] = []

    var body: some View {
        CueCard("Tones per contact",
                subtitle: "Save a tone for people you text often. Cue sees their name in the conversation and switches automatically.") {
            if saved.isEmpty {
                Text("No one saved yet. Pick a few people and Cue will use their tone without you choosing it each time.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 0) {
                    ForEach(saved, id: \.name) { entry in
                        HStack(spacing: 8) {
                            Text(entry.name)
                                .font(.subheadline)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Menu {
                                ForEach(Style.allCases) { style in
                                    Button(style.label) {
                                        model.store.setTone(style, for: entry.name)
                                        reload()
                                    }
                                }
                                Divider()
                                Button("Use default tone", role: .destructive) {
                                    model.store.setTone(nil, for: entry.name)
                                    reload()
                                }
                            } label: {
                                Text(entry.style.label)
                                    .font(.caption.weight(.medium))
                            }
                        }
                        .padding(.vertical, 8)
                        if entry.name != saved.last?.name {
                            Divider()
                        }
                    }
                }
            }

            Button {
                showingPicker = true
            } label: {
                Label("Choose people", systemImage: "person.crop.circle.badge.plus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Text("A name only matches when it appears in the conversation. \"Sam\" will not fire on the word \"same\".")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear(perform: reload)
        .sheet(isPresented: $showingPicker) {
            ContactTonePicker { names, style in
                for name in names {
                    model.store.setTone(style, for: name)
                }
                reload()
            }
        }
    }

    private func reload() {
        saved = model.store.contactTones
            .map { (name: $0.key, style: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// Multi-select contact list so a tone can be given to one person or to a whole
/// group in one pass. Names only; nothing else leaves Contacts.
private struct ContactTonePicker: View {

    let onApply: ([String], Style) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var names: [String] = []
    @State private var selected: Set<String> = []
    @State private var query = ""
    @State private var style: Style = .casual
    @State private var state: LoadState = .loading

    private enum LoadState {
        case loading
        case loaded
        case denied
        case failed
    }

    var body: some View {
        NavigationStack {
            Group {
                switch state {
                case .loading:
                    ProgressView("Reading Contacts…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .denied:
                    ContentUnavailableView {
                        Label("Contacts is off", systemImage: "person.crop.circle.badge.xmark")
                    } description: {
                        Text("Allow Cue to read Contacts in Settings, then come back. Cue only reads names to match them to a tone.")
                    } actions: {
                        Button("Open Settings") {
                            guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                            UIApplication.shared.open(url)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                case .failed:
                    ContentUnavailableView("Could not read Contacts",
                                           systemImage: "exclamationmark.triangle",
                                           description: Text("Try again in a moment."))
                case .loaded:
                    list
                }
            }
            .navigationTitle("Choose people")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(applyTitle) { apply() }
                        .disabled(selected.isEmpty)
                }
            }
            .safeAreaInset(edge: .bottom) { toolbar }
        }
        .task { await load() }
    }

    private var filtered: [String] {
        guard !query.isEmpty else { return names }
        return names.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    private var list: some View {
        List(filtered, id: \.self) { name in
            Button {
                if selected.contains(name) { selected.remove(name) } else { selected.insert(name) }
            } label: {
                HStack {
                    Text(name)
                    Spacer()
                    if selected.contains(name) {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.tint)
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .searchable(text: $query, prompt: "Search names")
    }

    private var toolbar: some View {
        VStack(spacing: 10) {
            Picker("Tone", selection: $style) {
                ForEach(Style.allCases.filter { $0 != .auto }) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.segmented)

            Text(style.hint)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
        .background(.bar)
    }

    private var applyTitle: String {
        selected.isEmpty ? "Apply" : "Apply to \(selected.count)"
    }

    private func apply() {
        guard !selected.isEmpty else { return }
        onApply(Array(selected), style)
        dismiss()
    }

    private func load() async {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        switch status {
        case .authorized, .limited:
            break
        case .notDetermined:
            let granted = await ContactBook.requestAccess()
            guard granted else {
                state = .denied
                return
            }
        default:
            state = .denied
            return
        }

        do {
            names = try await ContactBook.names()
            state = .loaded
        } catch {
            state = .failed
        }
    }
}

/// Thin wrapper over the Contacts framework so the view stays free of it.
private enum ContactBook {

    static func requestAccess() async -> Bool {
        await withCheckedContinuation { continuation in
            CNContactStore().requestAccess(for: .contacts) { granted, _ in
                continuation.resume(returning: granted)
            }
        }
    }

    static func names() async throws -> [String] {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = CNContactFetchRequest(keysToFetch: [
                    CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
                ] as [CNKeyDescriptor])
                request.sortOrder = .givenName

                var found: Set<String> = []
                do {
                    try CNContactStore().enumerateContacts(with: request) { contact, _ in
                        let name = CNContactFormatter.string(from: contact, style: .fullName)?
                            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        if !name.isEmpty { found.insert(name) }
                    }
                    continuation.resume(returning: found.sorted {
                        $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
                    })
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

// MARK: - Screenshot shortcut

/// One tap to add the shortcut that takes a screenshot and sends it to Cue.
/// Shortcuts can only be added by an iCloud link, so the card shows the manual
/// steps until `CueStore.screenshotShortcutURL` is set.
struct ShortcutCard: View {

    @Environment(\.openURL) private var openURL

    var body: some View {
        CueCard("Screenshot shortcut", subtitle: "Back Tap runs a shortcut that takes a screenshot and gives it to Cue. Cue cannot read the screen without it.") {
            if let url = CueStore.screenshotShortcutURL {
                Button {
                    openURL(url)
                } label: {
                    Label("Add the Cue shortcut", systemImage: "plus.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Text("Shortcuts opens. Tap Add Shortcut. Then Settings → Accessibility → Touch → Back Tap → Double Tap → Cue Screenshot.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Make it once in the Shortcuts app:")
                    .font(.subheadline.weight(.medium))
                Text("1. Tap + → Add Action → Take Screenshot.\n2. Add Action → Capture Screen with Cue (the Screenshot field takes the Screenshot from step 1).\n3. Name it Cue Screenshot.\n4. Settings → Accessibility → Touch → Back Tap → Double Tap → Cue Screenshot.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Local MLX models

struct LocalModelsCard: View {

    @EnvironmentObject private var model: CueAppModel
    @ObservedObject var localModels: LocalModelStore
    /// The model the user tapped Download on. Nothing downloads until they confirm.
    @State private var confirming: LocalModel?

    var body: some View {
        CueCard(
            "Local models (MLX)",
            subtitle: "Download a model onto this iPhone so drafting runs 100% offline with no server."
        ) {
            Picker("Engine", selection: Binding(
                get: { model.engine },
                set: { model.selectEngine($0) }
            )) {
                ForEach(CueEngine.allCases) { engine in
                    Text(engine.label).tag(engine)
                }
            }
            .pickerStyle(.segmented)

            Text(model.engine.hint)
                .font(.caption)
                .foregroundStyle(.secondary)

            connectionSummary

            if let freeGB = localModels.freeDiskGigabytes {
                Text(String(format: "Free storage on this iPhone: %.1f GB", freeGB))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                ForEach(LocalModelCatalog.ordered(downloaded: localModels.downloadedIDs)) { item in
                    modelRow(item)
                }
            }

            if let reason = OnDeviceDrafter.availabilityDescription {
                CueStatusLine(
                    symbol: "info.circle",
                    tint: .secondary,
                    text: "Apple Intelligence status: \(reason)"
                )
            } else {
                CueStatusLine(
                    symbol: "apple.logo",
                    tint: .secondary,
                    text: "Apple Intelligence is also ready on this iPhone."
                )
            }

            Text("Downloaded MLX models run directly in the Cue app with zero outside connectivity. Inside the system keyboard extension, iOS caps memory at ~40 MB, so the keyboard uses Apple on-device drafting.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .alert(
            "Download \(confirming?.name ?? "model")?",
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            presenting: confirming
        ) { item in
            Button("Download \(item.sizeLabel)") {
                model.downloadLocalModel(item)
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("This downloads \(item.sizeLabel) to this iPhone. It needs \(item.workingSetLabel). Use Wi-Fi: cellular data may be charged. You can cancel while it downloads and delete it later.")
        }
    }

    @ViewBuilder
    private var connectionSummary: some View {
        switch model.engine {
        case .localModel:
            if model.isLocalModelConnected, let active = model.activeLocalModel {
                CueStatusLine(
                    symbol: "checkmark.circle.fill",
                    tint: .green,
                    text: "Connected · answering with \(active.name)"
                )
            } else {
                CueStatusLine(
                    symbol: "arrow.down.circle",
                    tint: .orange,
                    text: "No local model downloaded yet. Tap Download below to connect."
                )
            }
        case .apple:
            if let reason = OnDeviceDrafter.availabilityDescription {
                CueStatusLine(
                    symbol: "exclamationmark.triangle.fill",
                    tint: .orange,
                    text: "Apple Intelligence unavailable: \(reason). Switch to Downloaded model for offline MLX."
                )
            } else {
                CueStatusLine(
                    symbol: "checkmark.seal.fill",
                    tint: .green,
                    text: "Connected · answering with Apple Intelligence"
                )
            }
        case .server:
            CueStatusLine(
                symbol: "desktopcomputer",
                tint: .secondary,
                text: "Using your Cue server below."
            )
        }
    }

    private func modelRow(_ item: LocalModel) -> some View {
        let state = localModels.state(for: item.id)
        let isSelected = (model.engine == .localModel && model.localModelID == item.id && state.isReady)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.name)
                            .font(.subheadline.weight(.semibold))
                        Text(item.sizeLabel)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if isSelected {
                            Text("Connected")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.16), in: Capsule())
                                .foregroundStyle(.green)
                        }
                    }
                    Text("\(item.bestFor) · \(item.ramNote)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                actionControl(for: item, state: state, isSelected: isSelected)
            }

            switch state {
            case .downloading(let fraction, let bytesPerSecond):
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                    HStack {
                        Text("\(Int((fraction * 100).rounded()))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let bps = bytesPerSecond, bps > 0 {
                            Text(String(format: "%.1f MB/s", bps / 1_000_000))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            case .failed(let reason):
                Text(reason)
                    .font(.caption2)
                    .foregroundStyle(.red)
            case .notDownloaded, .ready:
                EmptyView()
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? Color.green.opacity(0.08) : Color(.tertiarySystemGroupedBackground))
        )
    }

    @ViewBuilder
    private func actionControl(for item: LocalModel, state: LocalModelState, isSelected: Bool) -> some View {
        switch state {
        case .notDownloaded, .failed:
            Button("Download") {
                confirming = item
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        case .downloading:
            Button("Cancel") {
                model.cancelLocalModelDownload(item)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        case .ready:
            HStack(spacing: 6) {
                if !isSelected {
                    Button("Use") {
                        model.selectLocalModel(item)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                Button(role: .destructive) {
                    model.deleteLocalModel(item)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Delete \(item.name)")
            }
        }
    }
}

// MARK: - Preview

struct PreviewCard: View {

    @EnvironmentObject private var model: CueAppModel

    private let sampleThread = """
        Priya: Are we still on for Thursday at 3?
        Priya: I can push it to Friday morning if that helps.
        """

    var body: some View {
        CueCard("Try a reply", subtitle: "A made-up thread, not your messages. It runs the same request the keyboard runs.") {
            Text(sampleThread)
                .font(.callout)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(.tertiarySystemGroupedBackground))
                )

            onDeviceStatus

            HStack(spacing: 6) {
                Text("Tone:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(model.previewStyle.label)
                    .font(.caption.weight(.semibold))
                if model.previewStyleFromContact {
                    Text("· from contacts")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            Button {
                Task { await model.previewReplies() }
            } label: {
                if model.previewBusy {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    Label("Draft three replies", systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.previewBusy)

            ForEach(model.preview) { variant in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(variant.style.label.uppercased())
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button("Copy") { model.copy(variant.text) }
                            .font(.caption)
                    }
                    Text(variant.text)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    if !variant.why.isEmpty {
                        Text(variant.why)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color(.separator), lineWidth: 1)
                )
            }

            if let engine = model.previewEngine, !model.preview.isEmpty {
                engineBadge(engine)
            }
        }
    }

    /// Says up front which engine "Draft three replies" will use, so a red
    /// server card is not the only thing the user can see.
    @ViewBuilder
    private var onDeviceStatus: some View {
        switch model.engine {
        case .localModel:
            if model.isLocalModelConnected, let active = model.activeLocalModel {
                CueStatusLine(
                    symbol: "checkmark.seal.fill",
                    tint: .green,
                    text: "Connected to \(active.name). Replies run locally with no server."
                )
            } else {
                CueStatusLine(
                    symbol: "arrow.down.circle.fill",
                    tint: .orange,
                    text: "Download a local MLX model above to draft offline."
                )
            }
        case .apple:
            if let reason = OnDeviceDrafter.availabilityDescription {
                CueStatusLine(
                    symbol: "exclamationmark.triangle.fill",
                    tint: .orange,
                    text: "Apple Intelligence is off: \(reason). Switch to Downloaded model above."
                )
            } else {
                CueStatusLine(
                    symbol: "checkmark.seal.fill",
                    tint: .green,
                    text: "On-device drafting is ready. Replies work with no server."
                )
            }
        case .server:
            CueStatusLine(
                symbol: "desktopcomputer",
                tint: .secondary,
                text: "Replies will be drafted by your Cue server."
            )
        }
    }

    private func engineBadge(_ engine: String) -> some View {
        let isMLX = engine.hasPrefix("mlx:")
        let isApple = engine == OnDeviceDrafter.engineName
        let symbol = isMLX ? "cpu" : (isApple ? "iphone" : "desktopcomputer")
        let label: String
        if isMLX {
            let modelName = String(engine.dropFirst(4))
            label = "Written locally on this iPhone with \(modelName)."
        } else if isApple {
            label = "Written on this phone with Apple Intelligence."
        } else {
            label = "Written by the server."
        }
        return HStack(spacing: 6) {
            Image(systemName: symbol)
                .imageScale(.small)
                .foregroundStyle(.secondary)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Last capture

struct CaptureCard: View {

    @EnvironmentObject private var model: CueAppModel

    var body: some View {
        CueCard("Last capture", subtitle: "What the keyboard will read. Replaced on every capture.") {
            if let capture = model.capture {
                VStack(alignment: .leading, spacing: 8) {
                    Text(capture.text)
                        .font(.callout)
                        .lineLimit(8)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 6) {
                        Text(capture.engine)
                        Text("·")
                        Text(capture.createdAt.formatted(date: .omitted, time: .standard))
                        if !capture.redactions.isEmpty {
                            Text("·")
                            Text(capture.redactions.joined(separator: ", "))
                        }
                        Spacer(minLength: 0)
                        if capture.isFresh {
                            Text("fresh")
                                .foregroundStyle(.green)
                        } else {
                            Text("stale")
                                .foregroundStyle(.orange)
                        }
                    }
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(.tertiarySystemGroupedBackground))
                )
            } else {
                Text("Nothing captured yet. Take a screenshot and share it to Cue, or set up the Back Tap shortcut below.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Button("Reload", systemImage: "arrow.clockwise") { model.reloadCapture() }
                Button("Discard", systemImage: "trash", role: .destructive) { model.clearCapture() }
                    .disabled(model.capture == nil)
                Spacer(minLength: 0)
            }
            .buttonStyle(.bordered)
            .font(.callout)
        }
    }
}

// MARK: - The capture path

struct BackTapCard: View {

    var body: some View {
        CueCard("Capture the screen", subtitle: "A keyboard cannot see the app it sits in, so the screen is read just before you type. Two ways — the first needs no setup.") {
            heading("No shortcut needed")

            step(1, "Take a normal screenshot (Side + Volume Up).")
            step(2, "Tap the thumbnail, then tap **Share**.")
            step(3, "Pick **Cue** in the share sheet. It reads the screen and keeps the text for the keyboard.")

            Divider()
                .padding(.vertical, 4)

            heading("One double-tap with a shortcut")

            step(1, "Shortcuts → **+** → search **Cue** → **Apps → Cue → Capture Screen with Cue**.")
            step(2, "Add **Take Screenshot** above it, and set the Cue action's **Screenshot** field to the output of *Take Screenshot*.")
            step(3, "Settings → Accessibility → Touch → Back Tap → Double Tap → **Shortcuts** → the shortcut you just made.")
            step(4, "Double-tap the back of the phone anywhere, then tap into any text field. The replies are already in the keyboard bar.")

            Text("The action is called **Capture Screen with Cue**. You do not need **Save to Recents** — the screenshot goes straight into Cue.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.caption.weight(.bold).monospacedDigit())
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color(.tertiarySystemGroupedBackground)))
            Text(.init(text))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Banner

struct CueBanner: View {

    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
            Text(text)
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
    }
}
