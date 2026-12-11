//
//  MLXLocalDrafter.swift
//  Cue
//
//  Runs an already-downloaded MLX model strictly on-device inside the Cue app.
//  Never touches the network, never calls the Cue server, and keeps at most one
//  ModelContainer resident in memory (~1.2x weight size) at a time.
//

import Foundation
import Hub
import MLXLLM
import MLXLMCommon

enum MLXLocalDraftError: LocalizedError {
    case modelNotDownloaded(String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .modelNotDownloaded(let name):
            return "\(name) is not downloaded yet. Tap Download in Local models first."
        case .emptyResponse:
            return "The local model did not return a reply. Try tapping Draft replies again."
        }
    }
}

actor MLXLocalDrafter {

    static let shared = MLXLocalDrafter()

    private var loadedModelID: String?
    private var loadedContainer: ModelContainer?

    func unload() {
        loadedModelID = nil
        loadedContainer = nil
    }

    func draft(
        _ request: DraftRequest,
        model: LocalModel,
        directory: URL,
        hub: HubApi
    ) async throws -> (variants: [Variant], engine: String) {
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent("config.json").path) else {
            throw MLXLocalDraftError.modelNotDownloaded(model.name)
        }

        let container: ModelContainer
        if loadedModelID == model.id, let cached = loadedContainer {
            container = cached
        } else {
            // Evict the previous model before loading the new one so RAM stays bounded.
            loadedModelID = nil
            loadedContainer = nil

            let configuration = ModelConfiguration(directory: directory)
            let loaded = try await LLMModelFactory.shared.loadContainer(
                hub: hub,
                configuration: configuration
            )
            loadedModelID = model.id
            loadedContainer = loaded
            container = loaded
        }

        let count = max(1, min(request.variants, 5))
        let prompt = OnDeviceDrafter.buildPrompt(for: request, count: count, style: request.style)
        let session = ChatSession(
            container,
            instructions: OnDeviceDrafter.voiceInstructions,
            generateParameters: GenerateParameters(maxTokens: 400, temperature: 0.6, topP: 0.95)
        )
        let raw = try await session.respond(to: prompt)
        let parsed = OnDeviceDrafter.parse(raw, requestedStyle: request.style, limit: count)
        if !parsed.isEmpty {
            return (parsed, model.name)
        }

        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MLXLocalDraftError.emptyResponse
        }
        return ([Variant(style: request.style, text: trimmed, why: "Local MLX")], model.name)
    }
}
