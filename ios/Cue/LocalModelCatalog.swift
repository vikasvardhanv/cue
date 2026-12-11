//
//  LocalModelCatalog.swift
//  Cue
//
//  The models the app can download and run itself.
//
//  Why these six: each is a 4-bit MLX build of an instruction-tuned model that
//  actually fits a phone. Sizes are the real weight sizes from the Hugging Face
//  API, not guesses — the download card shows them before anyone taps Download,
//  because a 1.7 GB download on cellular is a decision, not a surprise.
//
//  Why so small: an MLX model needs roughly 1.2x its weight size in RAM while
//  generating. A 3B model at ~1.74 GB is the honest ceiling for a phone that is
//  also running Messages and Safari. Anything larger swaps or gets killed.
//

import Foundation

/// One downloadable model. Immutable: the live state (downloading, ready,
/// failed) lives in `LocalModelStore`, so this stays a plain description.
struct LocalModel: Identifiable, Hashable, Sendable {

    /// The Hugging Face repo id, which is also the download path on disk.
    let id: String

    /// What the row says. Kept short — the card is narrow.
    let name: String

    /// Downloadable weight size in gigabytes, from the Hub's file listing.
    let gigabytes: Double

    /// The smallest useful machine it fits on, in plain words.
    let ramNote: String

    /// One line on when to pick this over the others.
    let bestFor: String

    /// The file patterns to fetch. Every model in this catalog ships a single
    /// safetensors shard plus config and tokenizer JSON, so these two globs are
    /// the whole model — `downloadModel`'s own default set matches them.
    static let matching = ["*.safetensors", "*.json"]

    var sizeLabel: String {
        String(format: "%.2f GB", gigabytes)
    }

    /// ~1.2x weights, rounded up to something a human can hold in their head.
    var workingSetLabel: String {
        String(format: "about %.1f GB of RAM while writing", (gigabytes * 1.2).rounded(toPlaces: 1))
    }
}

extension Double {
    fileprivate func rounded(toPlaces places: Int) -> Double {
        let divisor = Foundation.pow(10.0, Double(places))
        return (self * divisor).rounded() / divisor
    }
}

enum LocalModelCatalog {

    /// Ordered smallest to largest, because the top row is the one people pick
    /// when they just want to see if this works.
    static let all: [LocalModel] = [
        LocalModel(
            id: "mlx-community/SmolLM-135M-Instruct-4bit",
            name: "SmolLM 135M",
            gigabytes: 0.08,
            ramNote: "Any iPhone",
            bestFor: "A quick test. Fastest by far, but the least convincing writer."
        ),
        LocalModel(
            id: "mlx-community/Qwen2.5-0.5B-Instruct-4bit",
            name: "Qwen2.5 0.5B",
            gigabytes: 0.28,
            ramNote: "Any iPhone",
            bestFor: "Short, plain replies. Good speed, occasionally terse."
        ),
        LocalModel(
            id: "mlx-community/Llama-3.2-1B-Instruct-4bit",
            name: "Llama 3.2 1B",
            gigabytes: 0.70,
            ramNote: "iPhone 13 or newer",
            bestFor: "The best balance of size, tone and speed on most phones."
        ),
        LocalModel(
            id: "mlx-community/Qwen2.5-1.5B-Instruct-4bit",
            name: "Qwen2.5 1.5B",
            gigabytes: 0.87,
            ramNote: "iPhone 14 or newer",
            bestFor: "More natural phrasing than the 1B, still quick."
        ),
        LocalModel(
            id: "mlx-community/Qwen3-1.7B-4bit",
            name: "Qwen3 1.7B",
            gigabytes: 0.97,
            ramNote: "iPhone 14 Pro or newer",
            bestFor: "Follows the tone instructions most reliably of the small ones."
        ),
        LocalModel(
            id: "mlx-community/Qwen2.5-3B-Instruct-4bit",
            name: "Qwen2.5 3B",
            gigabytes: 1.74,
            ramNote: "iPhone 15 Pro or newer",
            bestFor: "The best writing here. Largest download, slowest first reply."
        )
    ]

    /// The model the card suggests when nothing is downloaded yet.
    static var recommended: LocalModel {
        all.first { $0.id == "mlx-community/Llama-3.2-1B-Instruct-4bit" } ?? all[0]
    }

    static func model(withID id: String) -> LocalModel? {
        all.first { $0.id == id }
    }

    /// Sorted for display: what is already on the phone first, then the sizes.
    static func ordered(downloaded: Set<String>) -> [LocalModel] {
        let ready = all.filter { downloaded.contains($0.id) }
        let rest = all.filter { !downloaded.contains($0.id) }
        return ready + rest
    }
}
