import Foundation
import Testing
@testable import CardScanningKit

/// Runs the full pipeline over every fixture photo and writes the results to
/// `fixtures-baseline.json` next to this file — a human-readable snapshot of
/// what the parser does with the current fixture set.
///
/// Fixtures are grouped by filename: `1.jpg` and `1_2.jpg` are two sides of
/// one card and go through the pipeline as one scan batch (so a two-sided
/// card can auto-merge); a lone `2.jpg` is a one-photo card.
///
/// Regenerate after a parser change with
/// `swift test --filter regenerateFixtureBaseline`, then `git diff` the JSON
/// to see exactly which cards and fields moved.
struct FixtureBaselineTests {

    /// Photos the on-device model declines to classify, reproducibly, while
    /// classifying others in the same run — a guardrail refusal, not an
    /// outage. `CardIntelligence` falls back to pure heuristics by design, so
    /// their baseline entries are still real pipeline output; the expectation
    /// below stays strict everywhere else so a genuine outage still fails.
    static let modelDeclines: Set<String> = [
        "23.jpg", "24.jpg", "28.jpg", "44.jpg", "55.jpg", "57.jpg",
    ]

    @Test func regenerateFixtureBaseline() async throws {
        // Preflight before writing anything: without Apple Intelligence this
        // regeneration is heuristics-only and must never replace the real
        // pipeline baseline.
        let availabilityProbe = await CardIntelligence.classifyLines(["John Smith"], language: .en)
        try #require(
            availabilityProbe != nil,
            "Apple Intelligence unavailable — refusing to overwrite the real pipeline baseline"
        )

        let urls = Bundle.module.urls(forResourcesWithExtension: "jpg", subdirectory: "Fixtures") ?? []
        try #require(!urls.isEmpty, "no .jpg fixtures found")

        // "1_2" belongs to card "1"; sides sort base-first within a group.
        var groups: [String: [URL]] = [:]
        for url in urls {
            let name = url.deletingPathExtension().lastPathComponent
            let card = name.split(separator: "_").first.map(String.init) ?? name
            groups[card, default: []].append(url)
        }
        let orderedCards = groups.keys.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }

        var cards: [ParseHarness.CardJSON] = []
        for card in orderedCards {
            // Plain lexicographic puts the base photo before its "_2" side.
            let sides = groups[card]!.sorted { $0.lastPathComponent < $1.lastPathComponent }
            let paths = sides.map(\.path)
            let result = try await ParseHarness.run(imagePaths: paths)
            for side in result.sides {
                #expect(!side.lines.isEmpty, "\(side.file): OCR read nothing")
                #expect(
                    side.hints != nil || Self.modelDeclines.contains(side.file),
                    "\(side.file): Apple Intelligence unavailable — baseline would not cover the real pipeline"
                )
            }
            // Both paths ship: record what a device without Apple
            // Intelligence produces from the same photos.
            let plain = try await ParseHarness.run(imagePaths: paths, useIntelligence: false)
            cards.append(ParseHarness.cardJSON(result, heuristicsOnly: plain))
        }

        let data = try ParseHarness.jsonData(ParseHarness.Snapshot(language: "en", cards: cards))
        let output = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("fixtures-baseline.json")
        try data.write(to: output)
        print("baseline written: \(output.path) (\(cards.count) cards from \(urls.count) photos)")
    }
}
