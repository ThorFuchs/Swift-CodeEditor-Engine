// swift-tools-version: 6.4
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

// One package URL. CodeEditorSession is Foundation-only and needs no trait.
// Each adapter is opt-in through a trait, so a client that enables none
// resolves no third-party packages at all. SwiftPM unions the traits that
// different consumers request in one graph.
let package = Package(
    name: "Swift-CodeEditor-Engine",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "CodeEditorSession", targets: ["CodeEditorSession"]),
        .library(name: "CodeEditorUI", targets: ["CodeEditorUI"]),
        .library(name: "CodeEditorLSP", targets: ["CodeEditorLSP"]),
        .library(name: "CodeEditorDiff", targets: ["CodeEditorDiff"])
    ],
    traits: [
        .trait(name: "UI", description: "CodeEditorUI: SessionEditor on the TextKit 2 editor of Swift-Highlight (macOS and iOS 27)."),
        .trait(name: "LSP", description: "CodeEditorLSP: language services through Swift-LSP."),
        .trait(name: "Diff", description: "CodeEditorDiff: change bars through Swift-Diff."),
        .default(enabledTraits: [])
    ],
    dependencies: [
        .package(url: "https://github.com/ThorFuchs/Swift-Highlight.git", from: "1.12.0"),
        .package(url: "https://github.com/ThorFuchs/Swift-Diff.git", .upToNextMinor(from: "0.4.0")),
        .package(url: "https://github.com/ThorFuchs/Swift-LSP.git", .upToNextMinor(from: "0.5.1")),
        .package(url: "https://github.com/swiftlang/swift-tools-protocols.git", .upToNextMinor(from: "0.0.10"))
    ],
    targets: [
        .target(name: "CodeEditorSession"),
        .target(name: "CodeEditorLSP", dependencies: [
            "CodeEditorSession",
            .product(name: "SwiftLSP", package: "Swift-LSP", condition: .when(traits: ["LSP"])),
            .product(name: "SwiftLSPEditor", package: "Swift-LSP", condition: .when(traits: ["LSP"])),
            .product(name: "LanguageServerProtocol", package: "swift-tools-protocols", condition: .when(traits: ["LSP"])),
            .product(name: "SwiftHighlight", package: "Swift-Highlight", condition: .when(traits: ["LSP"]))
        ]),
        .target(name: "CodeEditorDiff", dependencies: [
            "CodeEditorSession",
            .product(name: "SwiftDiff", package: "Swift-Diff", condition: .when(traits: ["Diff"])),
            .product(name: "SwiftDiffHighlight", package: "Swift-Diff", condition: .when(traits: ["Diff"])),
            .product(name: "SwiftHighlight", package: "Swift-Highlight", condition: .when(traits: ["Diff"]))
        ]),
        .target(name: "CodeEditorUI", dependencies: [
            "CodeEditorSession",
            .product(name: "SwiftHighlightEditor", package: "Swift-Highlight",
                     condition: .when(platforms: [.macOS, .iOS], traits: ["UI"]))
        ]),
        .testTarget(name: "CodeEditorSessionTests", dependencies: ["CodeEditorSession"]),
        .testTarget(name: "AdapterTests", dependencies: [
            "CodeEditorSession",
            .target(name: "CodeEditorLSP", condition: .when(traits: ["LSP"])),
            .target(name: "CodeEditorDiff", condition: .when(traits: ["Diff"])),
            .target(name: "CodeEditorUI", condition: .when(platforms: [.macOS], traits: ["UI"])),
            .product(name: "SwiftHighlightEditor", package: "Swift-Highlight",
                     condition: .when(platforms: [.macOS], traits: ["UI"])),
            .product(name: "SwiftLSP", package: "Swift-LSP", condition: .when(traits: ["LSP"])),
            .product(name: "LanguageServerProtocol", package: "swift-tools-protocols", condition: .when(traits: ["LSP"])),
            .product(name: "SwiftHighlight", package: "Swift-Highlight", condition: .when(traits: ["LSP", "Diff"]))
        ])
    ]
)
