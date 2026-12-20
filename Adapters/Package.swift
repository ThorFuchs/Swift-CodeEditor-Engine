// swift-tools-version: 6.4
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

// A separate package keeps protocol and rendering dependencies out of the
// portable client's resolution graph during the spike.
let package = Package(
    name: "CodeEditorAdapters",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "CodeEditorLSP", targets: ["CodeEditorLSP"]),
        .library(name: "CodeEditorDiff", targets: ["CodeEditorDiff"]),
        .library(name: "CodeEditorUI", targets: ["CodeEditorUI"])
    ],
    dependencies: [
        .package(name: "Engine", path: ".."),
        .package(url: "https://github.com/ThorFuchs/Swift-Highlight.git", from: "1.12.0"),
        .package(url: "https://github.com/ThorFuchs/Swift-Diff.git", .upToNextMinor(from: "0.4.0")),
        .package(url: "https://github.com/ThorFuchs/Swift-LSP.git", .upToNextMinor(from: "0.5.1")),
        .package(url: "https://github.com/swiftlang/swift-tools-protocols.git", .upToNextMinor(from: "0.0.10"))
    ],
    targets: [
        .target(name: "CodeEditorLSP", dependencies: [
            .product(name: "CodeEditorSession", package: "Engine"),
            .product(name: "SwiftLSP", package: "Swift-LSP"),
            .product(name: "SwiftLSPEditor", package: "Swift-LSP"),
            .product(name: "LanguageServerProtocol", package: "swift-tools-protocols"),
            .product(name: "SwiftHighlight", package: "Swift-Highlight")
        ]),
        .target(name: "CodeEditorDiff", dependencies: [
            .product(name: "CodeEditorSession", package: "Engine"),
            .product(name: "SwiftDiff", package: "Swift-Diff"),
            .product(name: "SwiftDiffHighlight", package: "Swift-Diff"),
            .product(name: "SwiftHighlight", package: "Swift-Highlight")
        ]),
        .target(name: "CodeEditorUI", dependencies: [
            .product(name: "CodeEditorSession", package: "Engine"),
            .product(name: "SwiftHighlightEditor", package: "Swift-Highlight")
        ]),
        .testTarget(name: "AdapterTests", dependencies: [
            "CodeEditorLSP", "CodeEditorDiff",
            .target(name: "CodeEditorUI", condition: .when(platforms: [.macOS])),
            .product(name: "SwiftHighlightEditor", package: "Swift-Highlight", condition: .when(platforms: [.macOS])),
            .product(name: "CodeEditorSession", package: "Engine"),
            .product(name: "SwiftLSP", package: "Swift-LSP"),
            .product(name: "LanguageServerProtocol", package: "swift-tools-protocols"),
            .product(name: "SwiftHighlight", package: "Swift-Highlight")
        ])
    ]
)
