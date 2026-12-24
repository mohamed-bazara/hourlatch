// swift-tools-version: 6.2
import PackageDescription

// No external dependencies – by design (see docs/09-implementation-plan.md, 1.1).
let package = Package(
    name: "TrackerKit",
    defaultLocalization: "de",
    platforms: [.macOS("26.0")],
    products: [
        .library(
            name: "TrackerKit",
            targets: [
                "TrackerCore",
                "TrackerStorage",
                "TrackerClassification",
                "TrackerTimeModel",
                "TrackerSystem",
                "TrackerIntelligence",
            ]
        ),
    ],
    targets: [
        .target(name: "TrackerCore"),
        .target(name: "TrackerStorage", dependencies: ["TrackerCore"]),
        .target(name: "TrackerClassification", dependencies: ["TrackerCore"]),
        .target(name: "TrackerTimeModel", dependencies: ["TrackerCore"]),
        .target(
            name: "TrackerSystem",
            dependencies: ["TrackerCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "TrackerIntelligence",
            dependencies: ["TrackerCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "TrackerCoreTests", dependencies: ["TrackerCore"]),
        .testTarget(name: "TrackerStorageTests", dependencies: ["TrackerStorage"]),
        .testTarget(name: "TrackerClassificationTests", dependencies: ["TrackerClassification"]),
        .testTarget(name: "TrackerTimeModelTests", dependencies: ["TrackerTimeModel"]),
        .testTarget(name: "TrackerSystemTests", dependencies: ["TrackerSystem"]),
        .testTarget(name: "TrackerIntelligenceTests", dependencies: ["TrackerIntelligence"]),
        .testTarget(name: "PrivacyGuardTests"),
    ]
)
