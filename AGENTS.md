# BusinessCard project notes

## Layout

- `Sources/CardScanningKit/` — autonomous scanning/OCR/parsing/translation library.
- `Sources/parse-card/` — macOS CLI harness for parsing card photos.
- `Tests/CardScanningKitTests/` — regression suite, fixture photos, baseline and ground-truth JSON.
- `CardScanDemo/` — minimal iOS demo app using the local SwiftPM library.

## Verification

```bash
# Build library and CLI on macOS
swift build

# Parse fixture photos through the macOS harness
swift run parse-card --no-ai Tests/CardScanningKitTests/Fixtures/1.jpg Tests/CardScanningKitTests/Fixtures/1_2.jpg

# Full regression suite. Requires macOS 26+ with Apple Intelligence enabled;
# it fails loudly by design when the model is unavailable.
swift test

# AI-independent regression subset used on machines with Apple Intelligence off
swift test --skip 'regenerateFixtureBaseline|appleIntelligenceIsAvailable|stackedNameBeatsAServiceLineShapedLikeOne|nuruZiyaIsPersonLessWithTheRealStreetAddress'
```

The demo app project is `CardScanDemo/CardScanDemo.xcodeproj`, scheme
`CardScanDemo`. It references the root package as a local Swift package. On a
device the photo button opens VisionKit document scanning; in the simulator it
scans the bundled synthetic demo card through the real OCR/parser pipeline.

Do not regenerate `fixtures-baseline.json` unless Apple Intelligence is enabled:
`regenerateFixtureBaseline` intentionally requires model hints and otherwise
fails rather than treating heuristics-only output as the real pipeline.
