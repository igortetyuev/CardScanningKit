// swift-tools-version: 6.2
import PackageDescription

let appSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v5),
    .defaultIsolation(MainActor.self),
]

let package = Package(
    name: "CardScanningKit",
    platforms: [
        .iOS(.v18),
        .macOS(.v26),
    ],
    products: [
        .library(name: "CardScanningKit", targets: ["CardScanningKit"]),
        .executable(name: "parse-card", targets: ["parse-card"]),
    ],
    targets: [
        .target(
            name: "CardScanningKit",
            swiftSettings: appSettings
        ),
        .executableTarget(
            name: "parse-card",
            dependencies: ["CardScanningKit"],
            swiftSettings: appSettings
        ),
        .testTarget(
            name: "CardScanningKitTests",
            dependencies: ["CardScanningKit"],
            resources: [.copy("Fixtures"), .copy("fixtures-baseline.json"), .copy("fixtures-groundtruth.json")],
            swiftSettings: appSettings
        ),
    ]
)
