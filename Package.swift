// swift-tools-version: 6.4
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

let package = Package(
    name: "Swift-LSP",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "SwiftLSP", targets: ["SwiftLSP"]),
        .library(name: "SwiftLSPEditor", targets: ["SwiftLSPEditor"]),
    ],
    dependencies: [
        .package(url: "https://github.com/ThorFuchs/Swift-JSON.git", from: "1.12.0"),
        // LSP model types from Swift.org. 0.0.x releases may change API, so
        // stay below 0.1.0; CI builds against the newest matching release.
        .package(
            url: "https://github.com/swiftlang/swift-tools-protocols.git",
            .upToNextMinor(from: "0.0.10")
        ),
        // The editor and its overlays (SemanticHighlight, CodeDiagnostic,
        // edit observation) arrived in 1.5.1; CodeFix comes with 1.10.0 and
        // is on this branch until then.
        .package(url: "https://github.com/ThorFuchs/Swift-Highlight.git", branch: "claude/project-thread-76v2o9"),
    ],
    targets: [
        .target(
            name: "SwiftLSP",
            dependencies: [
                .product(name: "JSON", package: "Swift-JSON"),
                .product(name: "LanguageServerProtocol", package: "swift-tools-protocols"),
            ],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
                .enableUpcomingFeature("InternalImportsByDefault"),
            ]
        ),
        .target(
            name: "SwiftLSPEditor",
            dependencies: [
                "SwiftLSP",
                .product(name: "LanguageServerProtocol", package: "swift-tools-protocols"),
                .product(name: "SwiftHighlight", package: "Swift-Highlight"),
                .product(name: "SwiftHighlightEditor", package: "Swift-Highlight"),
            ],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
                .enableUpcomingFeature("InternalImportsByDefault"),
            ]
        ),
        .testTarget(
            name: "SwiftLSPEditorTests",
            dependencies: [
                "SwiftLSP",
                "SwiftLSPEditor",
                .product(name: "LanguageServerProtocol", package: "swift-tools-protocols"),
                .product(name: "SwiftHighlight", package: "Swift-Highlight"),
                .product(name: "SwiftHighlightEditor", package: "Swift-Highlight"),
            ]
        ),
        .testTarget(
            name: "SwiftLSPTests",
            dependencies: [
                "SwiftLSP",
                .product(name: "JSON", package: "Swift-JSON"),
                .product(name: "LanguageServerProtocol", package: "swift-tools-protocols"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
