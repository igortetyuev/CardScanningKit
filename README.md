# CardScanningKit

CardScanningKit is a standalone Swift package for scanning business cards on
Apple platforms and turning them into structured contact data. It combines
VisionKit document capture, Vision OCR, deterministic business-card parsing,
optional Apple Intelligence assistance, two-sided-card merging, and on-device
translation/transliteration support.

The repository also contains a minimal iOS demo app and a fast macOS command
line regression harness with real business-card fixtures.

## Features

- Document camera scanning through VisionKit on iOS.
- Vision OCR with language selection, language detection, orientation
  normalization, and automatic rotation.
- Deterministic business-card parser with language-specific keyword and tuning
  tables.
- Optional Apple Intelligence line classification and gap filling when the
  device supports it.
- Automatic merging of branded and contact sides of two-sided cards.
- Structured result model containing names, job title, company, email, phone
  numbers, website, address, notes, raw OCR text, card image data, and overlay
  data.
- ICU transliteration plus optional FoundationModels translation support.
- English, Turkish, Russian, German, French, and Spanish localization tables.
- `parse-card` macOS CLI for debugging real photos without a simulator.
- Regression suite with 69 fixture photos and a committed parser baseline.
- Minimal `CardScanDemo` iOS app demonstrating the complete scan flow.

## Requirements

- Xcode 26 or newer.
- iOS 18 or newer for applications using the library.
- macOS 26 or newer for the command line harness and regression tests.
- Apple Intelligence is optional at runtime. The parser falls back to the
  deterministic heuristic path when it is unavailable.
- Apple Intelligence must be enabled and downloaded to run the complete
  regression suite or regenerate the parser baseline.

## Repository layout

```text
Sources/CardScanningKit/       Library source code
Sources/parse-card/            macOS command line parsing utility
Tests/CardScanningKitTests/    Regression tests and parser baseline
Tests/CardScanningKitTests/Fixtures/
                               Real business-card fixture photos
CardScanDemo/                  Minimal iOS demo application
TESTING.md                     Harness and regression-suite documentation
```

## Build the package

```bash
swift build
```

The package builds the `CardScanningKit` library and the `parse-card`
executable.

## Use the library in an iOS app

Add this repository as a Swift Package dependency in Xcode, then import the
library:

```swift
import CardScanningKit
```

### Scan with the document camera

```swift
import SwiftUI
import CardScanningKit

struct ScanScreen: View {
    @State private var showScanner = false
    @State private var cards: [ParsedCardDraft] = []

    var body: some View {
        Button("Scan card") {
            showScanner = true
        }
        .fullScreenCover(isPresented: $showScanner) {
            DocumentScannerView(
                onComplete: { images in
                    showScanner = false
                    Task {
                        cards = try await BusinessCardScanner.scan(images: images)
                    }
                },
                onCancel: {
                    showScanner = false
                },
                onError: { error in
                    showScanner = false
                    print(error.localizedDescription)
                }
            )
        }
    }
}
```

The app target must include an `NSCameraUsageDescription` value in its
`Info.plist`.

### Scan existing images

```swift
let cards = try await BusinessCardScanner.scan(
    images: images,
    options: BusinessCardScanner.ScanOptions(
        languageSelection: CardLanguage.autoRawValue,
        useHDR: true,
        useIntelligence: true
    )
)
```

Consecutive images are treated as scan pages and passed through the two-sided
card merger.

### Parse plain OCR text

```swift
let draft = await BusinessCardScanner.parseText("""
    JORDAN REEVES
    Director of Operations
    VANTAGE LOGISTICS
    jordan@vantagelogistics.com
    """, useIntelligence: false)

print(draft.firstName)
print(draft.jobTitle)
print(draft.company)
```

### Translation and transliteration

```swift
let translated = CardTranslator.transliteratedParts(
    of: draft,
    toCode: "en"
)
```

Names, companies, and addresses are transliterated rather than translated.
When Apple Intelligence is available, `CardTranslator.translateWithAI` can
translate the job title and localize the other display fields on device.

## Run the demo app

Open:

```text
CardScanDemo/CardScanDemo.xcodeproj
```

Select the `CardScanDemo` scheme and run it. On a physical device, the photo
button opens the VisionKit document scanner. In the simulator, where no real
camera is available, the app scans a generated demo card through the same OCR
and parsing pipeline.

## Command line utility

Parse one or more card photos on macOS:

```bash
swift run parse-card photo.jpg
```

Parse two sides as one scan batch:

```bash
swift run parse-card front.jpg back.jpg
```

Use a specific card language:

```bash
swift run parse-card --language de photo.jpg
```

Run the deterministic heuristic pipeline without Apple Intelligence:

```bash
swift run parse-card --no-ai photo.jpg
```

The report prints OCR lines, Apple Intelligence hints when available, parsed
fields for each side, and the merged result.

## Tests and regression baseline

Run the complete regression suite:

```bash
swift test
```

The complete suite intentionally requires Apple Intelligence. It fails loudly
when the model is unavailable so heuristic-only output is never mistaken for
the full pipeline.

On a machine with Apple Intelligence switched off, run the deterministic
subset:

```bash
swift test --skip 'regenerateFixtureBaseline|appleIntelligenceIsAvailable|stackedNameBeatsAServiceLineShapedLikeOne|nuruZiyaIsPersonLessWithTheRealStreetAddress'
```

Regenerate the fixture baseline after an intentional parser change:

```bash
swift test --filter regenerateFixtureBaseline
```

Baseline regeneration refuses to overwrite the committed baseline when Apple
Intelligence is unavailable. See `TESTING.md` for the fixture format,
regression workflow, and the parser behaviors pinned by the test suite.

## Privacy

Scanning, OCR, parsing, translation, and Apple Intelligence processing are
performed on device. The library has no backend dependency and does not send
card data to a server.

## License

CardScanningKit is available under the MIT License. See `LICENSE` for details.
