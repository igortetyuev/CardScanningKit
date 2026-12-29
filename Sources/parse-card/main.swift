import CardScanningKit
import Foundation

// Usage: swift run parse-card [--language xx] [--no-ai] photo1.jpg [photo2.jpg ...]
// Consecutive photos are treated as one scan batch, so a two-sided card's
// pages auto-merge exactly as they do in the app. --no-ai skips Apple
// Intelligence entirely — the pipeline a device without it runs.

var arguments = Array(CommandLine.arguments.dropFirst())
var languageCode = "en"
if let flag = arguments.firstIndex(of: "--language"), flag + 1 < arguments.count {
    languageCode = arguments[flag + 1]
    arguments.removeSubrange(flag...flag + 1)
}
var useIntelligence = true
if let flag = arguments.firstIndex(of: "--no-ai") {
    useIntelligence = false
    arguments.remove(at: flag)
}
guard !arguments.isEmpty else {
    print("usage: parse-card [--language xx] [--no-ai] <photo> [<photo> ...]")
    exit(64)
}

do {
    let result = try await ParseHarness.run(
        imagePaths: arguments, languageCode: languageCode, useIntelligence: useIntelligence
    )
    print(ParseHarness.report(result))
} catch {
    print("error: \(error.localizedDescription)")
    exit(1)
}
