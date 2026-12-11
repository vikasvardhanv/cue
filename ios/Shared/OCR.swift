//
//  OCR.swift
//  Cue
//
//  Reading a screenshot on the phone.
//
//  This is the default vision path on purpose. A screenshot of a message thread
//  is about as private as data gets, so it is read with the device's own Vision
//  framework and only the resulting text goes to the server. The server has an
//  image path for clients without Vision, but the client uses it only when the
//  user explicitly turns it on.
//

import UIKit
import Vision

enum ScreenOCR {

    /// Text as a reader would scan it: top to bottom, left to right within a
    /// line. Vision returns observations in no useful order, and a reply written
    /// from shuffled lines is worse than no reply.
    static func text(from image: UIImage) async -> String {
        guard let cgImage = uprightCGImage(from: image) else { return "" }

        return await withCheckedContinuation { continuation in
            let request = VNRecognizeTextRequest { request, error in
                if let error {
                    NSLog("Cue: OCR failed: \(error.localizedDescription)")
                    continuation.resume(returning: "")
                    return
                }
                let observations = (request.results as? [VNRecognizedTextObservation]) ?? []
                let ordered = observations.sorted { lhs, rhs in
                    let dy = rhs.boundingBox.midY - lhs.boundingBox.midY
                    if abs(dy) > 0.012 { return dy < 0 }
                    return lhs.boundingBox.minX < rhs.boundingBox.minX
                }
                let lines = ordered.compactMap { $0.topCandidates(1).first?.string }
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                continuation.resume(returning: lines.joined(separator: "\n"))
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                NSLog("Cue: Vision request threw: \(error.localizedDescription)")
                continuation.resume(returning: "")
            }
        }
    }

    /// Draws the image back into a bitmap with its orientation applied. Vision
    /// otherwise reads sideways text out of a portrait photo taken in landscape.
    /// It also caps the long edge: a 2796 pt screenshot gains nothing from full
    /// resolution and everything from a faster read.
    static func uprightCGImage(from image: UIImage, maxDimension: CGFloat = 2200) -> CGImage? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image.cgImage }
        let scale = min(1, maxDimension / max(size.width, size.height))
        let target = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        let normalized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return normalized.cgImage
    }

    /// PNG base64 without the `data:` prefix, which is what `VisionRequest`
    /// expects. The server rejects a prefixed string as a bad image.
    static func pngBase64(from image: UIImage, maxDimension: CGFloat = 1600) -> String? {
        guard let cgImage = uprightCGImage(from: image, maxDimension: maxDimension) else { return nil }
        return UIImage(cgImage: cgImage).pngData()?.base64EncodedString()
    }
}
