#if os(macOS)
import AppKit
import Foundation
import Vision

/// macOS stand-in for the app's `CardOCR`, which cannot be linked here
/// because it imports UIKit. Everything that shapes recognition output is
/// kept identical: accurate level, the `recognitionSetup` language/correction
/// resolution (mirrored line-for-line from CardOCR.swift — keep in sync),
/// and top-candidate text with bounding-box heights.
nonisolated enum MacCardOCR {

    struct Line {
        let text: String
        let height: CGFloat
    }

    static let supportedLanguages: [String] = {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        return (try? request.supportedRecognitionLanguages()) ?? ["en-US"]
    }()

    /// Mirror of `CardOCR.recognitionSetup(for:supported:)`.
    static func recognitionSetup(for language: CardLanguage, supported: [String] = supportedLanguages) -> (languages: [String], correction: Bool) {
        var languages = supported.filter { $0.hasPrefix(language.rawValue) }
        let correction = !languages.isEmpty
        if languages.isEmpty {
            for candidate in language.visionCandidates.dropFirst() {
                languages += supported.filter { $0.hasPrefix(candidate) && !languages.contains($0) }
            }
        }
        if !languages.contains("en-US") {
            languages.append("en-US")
        }
        return (languages, correction)
    }

    static func recognize(imageAt path: String, language: CardLanguage) throws -> [Line] {
        guard let image = NSImage(contentsOfFile: path),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw NSError(domain: "MacCardOCR", code: 1, userInfo: [NSLocalizedDescriptionKey: "cannot load image at \(path)"])
        }
        let setup = recognitionSetup(for: language)
        nonisolated(unsafe) var lines: [Line] = []
        let request = VNRecognizeTextRequest { req, _ in
            lines = (req.results as? [VNRecognizedTextObservation] ?? []).compactMap { observation in
                guard let text = observation.topCandidates(1).first?.string else { return nil }
                return Line(text: text, height: observation.boundingBox.height)
            }
        }
        request.recognitionLevel = .accurate
        request.recognitionLanguages = setup.languages
        request.usesLanguageCorrection = setup.correction
        try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
        return lines
    }
}
#endif
