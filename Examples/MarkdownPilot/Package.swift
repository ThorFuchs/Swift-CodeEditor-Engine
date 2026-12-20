// swift-tools-version: 6.4
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

// Swift-Markdown-Engine declares its SwiftUI products only on Apple hosts.
var views: [Target.Dependency] = []
var nativeTests: [Target.Dependency] = []
#if os(macOS)
views = [
    .product(name: "CodeEditorUI", package: "Adapters"),
    .product(name: "SwiftUIMD", package: "Swift-Markdown-Engine"),
    .product(name: "SwiftHighlightSwiftUI", package: "Swift-Highlight")
]
nativeTests = [
    .product(name: "SwiftHighlightEditor", package: "Swift-Highlight"),
    .product(name: "SwiftUIMDEditor", package: "Swift-Markdown-Engine"),
    .product(name: "CodeEditorUI", package: "Adapters")
]
#endif

let package = Package(
    name: "MarkdownPilot",
    platforms: [.macOS(.v15), .iOS(.v18)],
    dependencies: [
        .package(name: "Engine", path: "../.."),
        .package(name: "Adapters", path: "../../Adapters"),
        // Keep prerelease dependencies in this external consumer.
        .package(url: "https://github.com/ThorFuchs/Swift-Markdown-Engine.git",
                 revision: "2f6914e29a1231b3384c0a7ed66d0eeef63e67d9", traits: []),
        .package(url: "https://github.com/ThorFuchs/Swift-Math-LSP.git",
                 revision: "2d51866202cbac506f5860fcabbe8390113bebfa"),
        .package(url: "https://github.com/ThorFuchs/Swift-Highlight.git", from: "1.12.0"),
        .package(url: "https://github.com/ThorFuchs/Swift-LSP.git", .upToNextMinor(from: "0.5.0")),
        .package(url: "https://github.com/swiftlang/swift-tools-protocols.git", .upToNextMinor(from: "0.0.10"))
    ],
    targets: [
        .executableTarget(name: "MarkdownPilot", dependencies: [
            .product(name: "CodeEditorSession", package: "Engine"),
            .product(name: "CodeEditorLSP", package: "Adapters"),
            .product(name: "MarkdownSemantics", package: "Swift-Markdown-Engine"),
            .product(name: "MarkdownSession", package: "Swift-Markdown-Engine"),
            .product(name: "SwiftMathLSP", package: "Swift-Math-LSP"),
            .product(name: "SwiftHighlight", package: "Swift-Highlight"),
            .product(name: "SwiftLSP", package: "Swift-LSP"),
            .product(name: "LanguageServerProtocol", package: "swift-tools-protocols")
        ] + views),
        .testTarget(name: "MarkdownPilotTests", dependencies: [
            "MarkdownPilot",
            .product(name: "CodeEditorSession", package: "Engine"),
            .product(name: "MarkdownSemantics", package: "Swift-Markdown-Engine"),
            .product(name: "MarkdownSession", package: "Swift-Markdown-Engine")
        ] + nativeTests)
    ]
)
