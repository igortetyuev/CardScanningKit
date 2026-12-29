#if os(macOS)
import Foundation

/// Public entry point for the CLI and tests: photo → OCR → Apple Intelligence
/// hints → parse → two-side merge, using the app's real pipeline throughout.
public enum ParseHarness {

    public struct SideResult {
        public let file: String
        /// OCR line text, parallel with `hints` and `heights`.
        public let lines: [String]
        public let heights: [CGFloat]
        /// Apple Intelligence hint per line ("personName", "address",
        /// "slogan", nil = no hint); nil array = model unavailable.
        public let hints: [String?]?
        let parsed: ParsedCard
    }

    public struct Result {
        public let sides: [SideResult]
        public let mergedCount: Int
        let merged: [ParsedCardDraft]
    }

    /// The app's scan pipeline for a batch of photos: per page OCR +
    /// `parseWithIntelligence` semantics (hints, then heuristics, then gap
    /// fill), then `CardSideMerger.mergingCompanySides` over the batch.
    ///
    /// With `useIntelligence: false` the model is skipped entirely — the
    /// pipeline a device with Apple Intelligence off, still downloading, or
    /// unsupported for the card's language actually runs. Both paths ship, so
    /// both are worth testing.
    public static func run(
        imagePaths: [String], languageCode: String = "en", useIntelligence: Bool = true
    ) async throws -> Result {
        let language = CardLanguage(rawValue: languageCode) ?? .en
        var sides: [SideResult] = []
        var drafts: [ParsedCardDraft] = []
        for path in imagePaths {
            let ocr = try MacCardOCR.recognize(imageAt: path, language: language)
            let lines = ocr.map(\.text)
            let heights = ocr.map(\.height)
            // Body of `CardParser.parseWithIntelligence`, unrolled so the
            // hints are also visible in the report.
            let hints = useIntelligence
                ? await CardIntelligence.classifyLines(lines, language: language)
                : nil
            var parsed = CardParser.parse(lines: lines, heights: heights, language: language, hints: hints)
            if useIntelligence {
                parsed = await CardIntelligence.fillGaps(in: parsed, lines: lines, language: language)
            }
            sides.append(SideResult(
                file: (path as NSString).lastPathComponent,
                lines: lines,
                heights: heights,
                hints: hints.map { $0.map { $0.map(Self.describe) } },
                parsed: parsed
            ))
            drafts.append(ParsedCardDraft(from: parsed))
        }
        let merged = CardSideMerger.mergingCompanySides(drafts)
        return Result(sides: sides, mergedCount: merged.count, merged: merged)
    }

    /// Human-readable report of a `run` result.
    public static func report(_ result: Result) -> String {
        var out: [String] = []
        for side in result.sides {
            out.append("=== \(side.file) ===")
            if side.hints == nil {
                out.append("  (Apple Intelligence hints UNAVAILABLE — heuristics only)")
            }
            for (i, line) in side.lines.enumerated() {
                let hint = side.hints?[i].map { " <\($0)>" } ?? ""
                out.append(String(format: "  [h=%.4f]%@ %@", side.heights[i], hint, line))
            }
            out.append(contentsOf: fieldLines(
                name: "\(side.parsed.firstName)|\(side.parsed.lastName)",
                title: side.parsed.jobTitle, company: side.parsed.company,
                email: side.parsed.email, phones: side.parsed.phones,
                website: side.parsed.website, address: side.parsed.address,
                notes: side.parsed.notes))
        }
        out.append("=== MERGED: \(result.mergedCount) card(s) ===")
        for draft in result.merged {
            out.append(contentsOf: fieldLines(
                name: "\(draft.firstName)|\(draft.lastName)",
                title: draft.jobTitle, company: draft.company,
                email: draft.email, phones: draft.phones,
                website: draft.website, address: draft.address,
                notes: draft.notes))
            out.append("  mergedFromTwoSides: \(draft.mergedFromTwoSides)")
        }
        return out.joined(separator: "\n")
    }

    // MARK: - JSON snapshot

    /// One parsed field set, shared between a side's parse and a merged card.
    /// `mergedFromTwoSides` is only present on merged entries.
    public struct PhoneJSON: Codable {
        public let kind: String
        public let number: String
    }

    public struct FieldsJSON: Codable {
        public var firstName = "", lastName = "", jobTitle = "", company = ""
        public var email = "", website = "", address = ""
        /// Newline-separated notes lines, in card order.
        public var notes = ""
        /// Every number on the card, in card order, with its kind.
        public var phones: [PhoneJSON] = []
        public var mergedFromTwoSides: Bool?
    }

    public struct LineJSON: Codable {
        public let text: String
        /// Normalized OCR box height, rounded to 4 decimals for readability.
        public let height: Double
        /// Apple Intelligence hint ("personName", "address", "slogan").
        public let hint: String?
    }

    public struct SideJSON: Codable {
        public let file: String
        public let appleIntelligence: Bool
        public let lines: [LineJSON]
        public let parsed: FieldsJSON
    }

    public struct CardJSON: Codable {
        public let files: [String]
        public let sides: [SideJSON]
        public let mergedCount: Int
        public let merged: [FieldsJSON]
        /// The same photos parsed with Apple Intelligence skipped — what a
        /// device with the model off, downloading, or unsupported produces.
        public let heuristicsOnly: HeuristicsOnlyJSON?
    }

    /// The no-model run, fields only: the OCR lines are identical to the
    /// Apple Intelligence run above, so only the parse results differ.
    public struct HeuristicsOnlyJSON: Codable {
        public let sides: [FieldsJSON]
        public let mergedCount: Int
        public let merged: [FieldsJSON]
    }

    /// The whole fixture set as one document, ready for `jsonData`.
    public struct Snapshot: Codable {
        public let language: String
        public let cards: [CardJSON]
        public init(language: String, cards: [CardJSON]) {
            self.language = language
            self.cards = cards
        }
    }

    /// A `run` result as one snapshot card entry. Pass the same photos'
    /// no-model run as `heuristicsOnly` to record both paths side by side.
    public static func cardJSON(_ result: Result, heuristicsOnly: Result? = nil) -> CardJSON {
        CardJSON(
            files: result.sides.map(\.file),
            sides: result.sides.map { side in
                SideJSON(
                    file: side.file,
                    appleIntelligence: side.hints != nil,
                    lines: side.lines.indices.map { i in
                        LineJSON(
                            text: side.lines[i],
                            height: (Double(side.heights[i]) * 10000).rounded() / 10000,
                            hint: side.hints?[i]
                        )
                    },
                    parsed: fieldsJSON(from: side.parsed)
                )
            },
            mergedCount: result.mergedCount,
            merged: result.merged.map(fieldsJSON(from:)),
            heuristicsOnly: heuristicsOnly.map { plain in
                HeuristicsOnlyJSON(
                    sides: plain.sides.map { fieldsJSON(from: $0.parsed) },
                    mergedCount: plain.mergedCount,
                    merged: plain.merged.map(fieldsJSON(from:))
                )
            }
        )
    }

    /// Stable human-readable encoding: pretty-printed, sorted keys (encoder
    /// key order is otherwise arbitrary and would make every regeneration a
    /// noisy diff), no escaped slashes.
    public static func jsonData(_ snapshot: Snapshot) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(snapshot)
    }

    private static func fieldsJSON(from parsed: ParsedCard) -> FieldsJSON {
        var fields = FieldsJSON()
        fields.firstName = parsed.firstName; fields.lastName = parsed.lastName
        fields.jobTitle = parsed.jobTitle; fields.company = parsed.company
        fields.email = parsed.email; fields.website = parsed.website
        fields.address = parsed.address; fields.notes = parsed.notes
        fields.phones = parsed.phones.map { PhoneJSON(kind: $0.kind.rawValue, number: $0.number) }
        return fields
    }

    private static func fieldsJSON(from draft: ParsedCardDraft) -> FieldsJSON {
        var fields = FieldsJSON()
        fields.firstName = draft.firstName; fields.lastName = draft.lastName
        fields.jobTitle = draft.jobTitle; fields.company = draft.company
        fields.email = draft.email; fields.website = draft.website
        fields.address = draft.address; fields.notes = draft.notes
        fields.phones = draft.phones.map { PhoneJSON(kind: $0.kind.rawValue, number: $0.number) }
        fields.mergedFromTwoSides = draft.mergedFromTwoSides
        return fields
    }

    // MARK: - Test accessors (internal — tests use @testable import)

    static func parsedSide(_ result: Result, _ index: Int) -> ParsedCard { result.sides[index].parsed }
    static func mergedDrafts(_ result: Result) -> [ParsedCardDraft] { result.merged }

    nonisolated private static func describe(_ hint: CardLineHint) -> String {
        switch hint {
        case .personName: return "personName"
        case .address: return "address"
        case .slogan: return "slogan"
        }
    }

    private static func fieldLines(
        name: String, title: String, company: String, email: String,
        phones: [CardPhone], website: String, address: String, notes: String
    ) -> [String] {
        let parts = name.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        let numbers = phones.map { "\($0.kind.rawValue): '\($0.number)'" }.joined(separator: "  ")
        return [
            "  name:    '\(parts[0])' '\(parts.count > 1 ? parts[1] : "")'",
            "  title:   '\(title)'    company: '\(company)'",
            "  email:   '\(email)'",
            "  phones:  \(numbers.isEmpty ? "-" : numbers)",
            "  website: '\(website)'  address: '\(address)'",
            "  notes:   '\(notes.replacingOccurrences(of: "\n", with: " ⏎ "))'",
        ]
    }
}
#endif
