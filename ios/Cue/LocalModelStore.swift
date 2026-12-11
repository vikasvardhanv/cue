//
//  LocalModelStore.swift
//  Cue
//
//  Downloads, verifies, and removes MLX models inside Application Support.
//  Weights live in `<Application Support>/models` (excluded from backup) so iOS
//  does not purge them like Caches and they never appear in Files.app.
//

import Foundation
import Hub

enum LocalModelState: Equatable {
    case notDownloaded
    case downloading(fraction: Double, bytesPerSecond: Double?)
    case ready
    case failed(String)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    var isDownloading: Bool {
        if case .downloading = self { return true }
        return false
    }
}

@MainActor
final class LocalModelStore: ObservableObject {

    @Published private(set) var states: [String: LocalModelState] = [:]
    @Published private(set) var freeDiskGigabytes: Double?

    let hub: HubApi
    private let modelsRoot: URL
    private var downloadTasks: [String: Task<Void, Never>] = [:]

    init() {
        let base = Self.makeModelsRoot()
        self.modelsRoot = base
        self.hub = HubApi(downloadBase: base)
        refreshStates()
    }

    private static func makeModelsRoot() -> URL {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        var root = appSupport.appendingPathComponent("models", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
        return root
    }

    func localDirectory(for modelID: String) -> URL {
        hub.localRepoLocation(Hub.Repo(id: modelID))
    }

    func state(for modelID: String) -> LocalModelState {
        states[modelID] ?? .notDownloaded
    }

    var downloadedIDs: Set<String> {
        Set(states.compactMap { $0.value.isReady ? $0.key : nil })
    }

    /// True only when both `config.json` and at least one `.safetensors` weight
    /// file exist in the model's local directory.
    func isReadyOnDisk(_ modelID: String) -> Bool {
        let dir = localDirectory(for: modelID)
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: dir.path) else {
            return false
        }
        let hasConfig = items.contains("config.json")
        let hasWeights = items.contains { $0.hasSuffix(".safetensors") }
        return hasConfig && hasWeights
    }

    func refreshStates() {
        for model in LocalModelCatalog.all {
            if case .downloading = states[model.id] {
                continue
            }
            states[model.id] = isReadyOnDisk(model.id) ? .ready : .notDownloaded
        }
        refreshFreeSpace()
    }

    func refreshFreeSpace() {
        if let values = try? modelsRoot.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let bytes = values.volumeAvailableCapacityForImportantUsage {
            freeDiskGigabytes = Double(bytes) / 1_000_000_000.0
        } else if let values = try? modelsRoot.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
                  let bytes = values.volumeAvailableCapacity {
            freeDiskGigabytes = Double(bytes) / 1_000_000_000.0
        } else {
            freeDiskGigabytes = nil
        }
    }

    func download(_ model: LocalModel, onReady: (@MainActor () -> Void)? = nil) {
        if isReadyOnDisk(model.id) {
            states[model.id] = .ready
            onReady?()
            return
        }

        refreshFreeSpace()
        let requiredGB = model.gigabytes + 0.5
        if let free = freeDiskGigabytes, free < requiredGB {
            states[model.id] = .failed(
                String(format: "Needs about %.1f GB free (%.1f GB available).", requiredGB, free)
            )
            return
        }

        downloadTasks[model.id]?.cancel()
        states[model.id] = .downloading(fraction: 0, bytesPerSecond: nil)

        let hub = self.hub
        let repo = Hub.Repo(id: model.id)
        let matching = LocalModel.matching

        let task = Task { [weak self] in
            do {
                _ = try await hub.snapshot(
                    from: repo,
                    revision: "main",
                    matching: matching
                ) { [weak self] progress, speed in
                    let fraction = min(max(progress.fractionCompleted, 0), 1)
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if case .downloading = self.states[model.id] {
                            self.states[model.id] = .downloading(
                                fraction: fraction,
                                bytesPerSecond: speed
                            )
                        }
                    }
                }

                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.downloadTasks[model.id] = nil
                    self.refreshFreeSpace()
                    if self.isReadyOnDisk(model.id) {
                        self.states[model.id] = .ready
                        onReady?()
                    } else {
                        self.states[model.id] = .failed("Download finished, but model files are incomplete.")
                    }
                }
            } catch is CancellationError {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.downloadTasks[model.id] = nil
                    self.states[model.id] = self.isReadyOnDisk(model.id) ? .ready : .notDownloaded
                }
            } catch {
                let ns = error as NSError
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.downloadTasks[model.id] = nil
                    if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled {
                        self.states[model.id] = self.isReadyOnDisk(model.id) ? .ready : .notDownloaded
                    } else {
                        self.states[model.id] = .failed(Self.readableDownloadError(error))
                    }
                }
            }
        }

        downloadTasks[model.id] = task
    }

    func cancelDownload(for modelID: String) {
        downloadTasks[modelID]?.cancel()
        downloadTasks[modelID] = nil
        states[modelID] = isReadyOnDisk(modelID) ? .ready : .notDownloaded
    }

    func delete(_ modelID: String) {
        downloadTasks[modelID]?.cancel()
        downloadTasks[modelID] = nil
        let dir = localDirectory(for: modelID)
        try? FileManager.default.removeItem(at: dir)
        states[modelID] = .notDownloaded
        refreshFreeSpace()
    }

    private static func readableDownloadError(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
                return "No internet connection for the download."
            case NSURLErrorTimedOut:
                return "Download timed out. Tap Download to resume."
            default:
                break
            }
        }
        return error.localizedDescription
    }
}
