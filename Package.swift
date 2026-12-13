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
        // LSP model types from Swift.org. The package publishes development
        // snapshots only, so it is pinned to the commit of
        // swift-DEVELOPMENT-SNAPSHOT-2026-12-10-a until a versioned release
        // exists; see THIRD_PARTY_NOTICES.md and issue #1.
        .package(
            url: "https://github.com/swiftlang/swift-tools-protocols.git",
            revision: "efc74460b73040add9091b043708fd5cacc86e1b"
        ),
        // The editor and its overlays (SemanticHighlight, CodeDiagnostic,
        // edit observation) arrived in 1.5.1.
        .package(url: "https://github.com/ThorFuchs/Swift-Highlight.git", from: "1.5.1"),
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
