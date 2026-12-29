#if canImport(UIKit)
import Foundation
import Vision
import UIKit

extension CGImagePropertyOrientation {
    /// UIImage keeps EXIF rotation in imageOrientation while cgImage stays
    /// unrotated — Vision needs to be told which way is up.
    nonisolated init(_ orientation: UIImage.Orientation) {
        switch orientation {
        case .up: self = .up
        case .down: self = .down
        case .left: self = .left
        case .right: self = .right
        case .upMirrored: self = .upMirrored
        case .downMirrored: self = .downMirrored
        case .leftMirrored: self = .leftMirrored
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}

public nonisolated enum CardOCR {
    /// Languages Vision's accurate recognizer supports on this device, in
    /// Vision's own preference order.
    public static let supportedLanguages: [String] = {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        return (try? request.supportedRecognitionLanguages()) ?? ["en-US"]
    }()

    /// Resolves the card language into Vision's recognition setup. English is
    /// always kept as a secondary language — cards carry ASCII emails, URLs, and
    /// English titles regardless of locale. Language correction stays on only
    /// when Vision genuinely has the selected language; when a diacritic proxy
    /// is the best available (see `CardLanguage.visionCandidates`), correction
    /// is disabled so a foreign dictionary can't rewrite the proxy's output.
    ///
    /// Pure over `supported` so tests can simulate devices with other model sets.
    public static func recognitionSetup(for language: CardLanguage, supported: [String] = supportedLanguages) -> (languages: [String], correction: Bool) {
        // The language's own model wins outright; proxies are consulted only
        // when Vision has no native model at all.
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

    public static func recognizeText(in image: UIImage, language: CardLanguage = .en) async throws -> [String] {
        try await recognizeLines(in: image, language: language).map { $0.text }
    }

    /// Resolves the stored picker selection to a concrete language. "Auto"
    /// costs one extra OCR pass: read with Vision's own language detection,
    /// identify the language from the text, and let the caller re-run
    /// recognition with the proper per-language setup. Falls back to English
    /// when detection has nothing to work with.
    public static func resolveLanguage(selection raw: String, image: UIImage) async -> CardLanguage {
        guard raw == CardLanguage.autoRawValue else {
            return CardLanguage(rawValue: raw) ?? .en
        }
        let lines = (try? await recognizeLines(in: image, detectingLanguage: true)) ?? []
        return CardLanguage.detect(in: lines.map { $0.text }.joined(separator: "\n")) ?? .en
    }

    /// Runs OCR and, when the text on the card appears vertically (the card was
    /// photographed sideways), retries with the image rotated 90° both ways and
    /// keeps whichever orientation reads best. Returns the lines from the winning
    /// pass plus the rotation applied, so callers can rotate the stored photo to
    /// match — boxes and image then line up with horizontal, readable text.
    ///
    /// Portrait-format cards whose text is already horizontal are left untouched:
    /// their line boxes are wider than tall, so rotation is never attempted.
    public static func recognizeLinesAutoRotated(in image: UIImage, language: CardLanguage = .en) async throws -> (lines: [OCRLine], rotation: CardRotation) {
        let base = try await recognizeLines(in: image, language: language)
        guard looksVertical(base, imageSize: image.size) else {
            return (base, .none)
        }

        let cwImage = image.rotated90(clockwise: true)
        let ccwImage = image.rotated90(clockwise: false)
        let cw = (try? await recognizeLines(in: cwImage, language: language)) ?? []
        let ccw = (try? await recognizeLines(in: ccwImage, language: language)) ?? []

        let baseScore = score(base)
        let cwScore = score(cw)
        let ccwScore = score(ccw)
        // A rotation wins if it reads at least as much text as the vertical pass
        // (small tolerance) and its own lines are horizontal.
        let threshold = max(1, Int(Double(baseScore) * 0.8))

        if cwScore >= ccwScore, cwScore >= threshold, !looksVertical(cw, imageSize: cwImage.size) {
            return (cw, .clockwise)
        }
        if ccwScore > cwScore, ccwScore >= threshold, !looksVertical(ccw, imageSize: ccwImage.size) {
            return (ccw, .counterclockwise)
        }
        return (base, .none)
    }

    /// True when most meaningful lines are taller than wide in pixel terms —
    /// i.e. the text runs vertically — or when almost nothing was recognized
    /// (Vision struggles with sideways text, so a rotation retry is worth it).
    private static func looksVertical(_ lines: [OCRLine], imageSize: CGSize) -> Bool {
        let meaningful = lines.filter { $0.text.trimmingCharacters(in: .whitespaces).count >= 3 }
        guard !meaningful.isEmpty else { return true }
        let vertical = meaningful.filter { line in
            let w = line.box.width * imageSize.width
            let h = line.box.height * imageSize.height
            return h > w
        }
        return vertical.count * 2 > meaningful.count
    }

    private static func score(_ lines: [OCRLine]) -> Int {
        lines.reduce(0) { $0 + $1.text.trimmingCharacters(in: .whitespaces).count }
    }

    /// Recognizes text lines together with their normalized bounding boxes.
    /// `detectingLanguage` runs the language-agnostic first pass for Auto mode:
    /// Vision detects the script itself, correction stays off so no dictionary
    /// skews the text the language identifier will read.
    public static func recognizeLines(in image: UIImage, language: CardLanguage = .en, detectingLanguage: Bool = false) async throws -> [OCRLine] {
        guard let cgImage = image.cgImage else { return [] }
        let setup = recognitionSetup(for: language)
        return try await withCheckedThrowingContinuation { continuation in
            // When perform(_:) fails, Vision invokes the request's completion
            // handler with the error AND throws — guard against resuming twice.
            nonisolated(unsafe) var didResume = false
            let request = VNRecognizeTextRequest { req, error in
                guard !didResume else { return }
                didResume = true
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let lines: [OCRLine] = (req.results as? [VNRecognizedTextObservation] ?? [])
                    .compactMap { observation in
                        guard let text = observation.topCandidates(1).first?.string else { return nil }
                        let b = observation.boundingBox
                        // Vision uses a bottom-left origin; flip to top-left.
                        let flipped = CGRect(x: b.origin.x, y: 1 - b.origin.y - b.height, width: b.width, height: b.height)
                        return OCRLine(text: text, box: flipped)
                    }
                continuation.resume(returning: lines)
            }
            request.recognitionLevel = .accurate
            if detectingLanguage {
                request.automaticallyDetectsLanguage = true
                request.usesLanguageCorrection = false
            } else {
                request.recognitionLanguages = setup.languages
                request.usesLanguageCorrection = setup.correction
            }
            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: CGImagePropertyOrientation(image.imageOrientation), options: [:])
            do {
                try handler.perform([request])
            } catch {
                guard !didResume else { return }
                didResume = true
                continuation.resume(throwing: error)
            }
        }
    }
}

public extension UIImage {
    /// Re-renders the image so its pixel data matches its display orientation.
    /// OCR runs on raw `cgImage` pixels; without this, boxes from a rotated
    /// photo wouldn't line up with the image shown on screen.
    nonisolated func normalizedUpOrientation() -> UIImage {
        guard imageOrientation != .up else { return self }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = scale
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// Returns the image physically rotated 90° (pixels re-rendered, not just
    /// orientation metadata), so OCR boxes and on-screen display stay aligned.
    nonisolated func rotated90(clockwise: Bool) -> UIImage {
        let newSize = CGSize(width: size.height, height: size.width)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = scale
        return UIGraphicsImageRenderer(size: newSize, format: format).image { ctx in
            let c = ctx.cgContext
            c.translateBy(x: newSize.width / 2, y: newSize.height / 2)
            c.rotate(by: clockwise ? .pi / 2 : -.pi / 2)
            draw(in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
        }
    }

    /// Applies the rotation chosen by `CardOCR.recognizeLinesAutoRotated`.
    nonisolated func rotated(_ rotation: CardRotation) -> UIImage {
        switch rotation {
        case .none: return self
        case .clockwise: return rotated90(clockwise: true)
        case .counterclockwise: return rotated90(clockwise: false)
        }
    }
}
#endif
