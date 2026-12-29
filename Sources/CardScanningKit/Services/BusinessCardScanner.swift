import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// High-level autonomous scanning pipeline: image normalization, optional HDR
/// enhancement, language resolution, Vision OCR, optional Apple Intelligence
/// assistance, heuristic parsing, overlay generation, and two-sided merging.
public nonisolated enum BusinessCardScanner {

    public nonisolated struct ScanOptions: Sendable {
        /// `CardLanguage.autoRawValue` or one of `CardLanguage.rawValue`.
        public var languageSelection: String
        public var useHDR: Bool
        public var useIntelligence: Bool

        public init(
            languageSelection: String = CardLanguage.autoRawValue,
            useHDR: Bool = true,
            useIntelligence: Bool = true
        ) {
            self.languageSelection = languageSelection
            self.useHDR = useHDR
            self.useIntelligence = useIntelligence
        }
    }

    public nonisolated enum ScanError: Error, LocalizedError, Sendable {
        case noImages
        case noCards

        public var errorDescription: String? {
            switch self {
            case .noImages: return "No card images were provided."
            case .noCards: return "No scanned cards were produced."
            }
        }
    }

    /// Parses already extracted/plain text without requiring an image or a
    /// camera. Useful for pasted OCR text and for tests on every platform.
    public static func parseText(
        _ text: String,
        languageSelection: String = CardLanguage.autoRawValue,
        useIntelligence: Bool = true
    ) async -> ParsedCardDraft {
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let language: CardLanguage
        if languageSelection == CardLanguage.autoRawValue {
            language = CardLanguage.detect(in: lines.joined(separator: "\n")) ?? .en
        } else {
            language = CardLanguage(rawValue: languageSelection) ?? .en
        }
        let parsed: ParsedCard
        if useIntelligence {
            parsed = await CardParser.parseWithIntelligence(lines: lines, language: language)
        } else {
            parsed = CardParser.parse(lines: lines, language: language)
        }
        var draft = ParsedCardDraft(from: parsed)
        if draft.rawText.isEmpty { draft.rawText = text }
        return draft
    }

#if canImport(UIKit)
    /// Scans one or more card photos. Consecutive photos are treated as scan
    /// pages and then passed through the same company-side merger as the
    /// original app, so a branded face and a contact face become one card.
    ///
    /// A page that fails OCR is preserved as a photo-only draft (the original
    /// app's behavior). If every page fails, the first OCR error is thrown.
    public static func scan(
        images: [UIImage],
        options: ScanOptions = ScanOptions(),
        source: CardCaptureSource = .camera
    ) async throws -> [ParsedCardDraft] {
        guard !images.isEmpty else { throw ScanError.noImages }
        var scanned: [ParsedCardDraft] = []
        var firstError: Error?
        var successfulPages = 0

        for original in images {
            do {
                let upright: UIImage = await Task.detached(priority: .userInitiated) {
                    let normalized = original.normalizedUpOrientation()
                    return options.useHDR ? HDREnhancer.enhance(normalized) : normalized
                }.value
                let language = await CardOCR.resolveLanguage(selection: options.languageSelection, image: upright)
                let result = try await CardOCR.recognizeLinesAutoRotated(in: upright, language: language)
                let parsed: ParsedCard
                if options.useIntelligence {
                    parsed = await CardParser.parseWithIntelligence(
                        lines: result.lines.map(\.text),
                        heights: result.lines.map(\.box.height),
                        language: language
                    )
                } else {
                    parsed = CardParser.parse(
                        lines: result.lines.map(\.text),
                        heights: result.lines.map(\.box.height),
                        language: language
                    )
                }

                var draft = ParsedCardDraft(from: parsed)
                draft.imageData = original.normalizedUpOrientation()
                    .rotated(result.rotation)
                    .jpegData(compressionQuality: 0.8)
                draft.overlayData = RecognitionOverlay.encode(
                    RecognitionOverlay.build(ocrLines: result.lines, sources: parsed.sourceLineIndexes)
                )
                draft.captureSource = source
                scanned.append(draft)
                successfulPages += 1
            } catch {
                if firstError == nil { firstError = error }
                var draft = ParsedCardDraft()
                draft.imageData = original.normalizedUpOrientation().jpegData(compressionQuality: 0.8)
                draft.captureSource = source
                scanned.append(draft)
            }
        }

        if successfulPages == 0, let firstError {
            throw firstError
        }
        return CardSideMerger.mergingCompanySides(scanned)
    }

    /// Convenience single-image variant for the common scan-one-card flow.
    public static func scan(
        image: UIImage,
        options: ScanOptions = ScanOptions(),
        source: CardCaptureSource = .camera
    ) async throws -> ParsedCardDraft {
        guard let card = try await scan(images: [image], options: options, source: source).first else {
            throw ScanError.noCards
        }
        return card
    }
#endif
}
