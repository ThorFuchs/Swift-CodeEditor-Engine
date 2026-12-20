// swift-tools-version: 6.4
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

var ui: [Target.Dependency] = []
var nativeTests: [Target.Dependency] = []
var apps: [Target] = []
#if os(macOS)
// These products are declared only when the manifest runs on an Apple host.
ui = [
    .product(name: "CodeEditorUI", package: "Adapters"),
    .product(name: "SwiftUIMDEditor", package: "Swift-Markdown-Engine"),
    .product(name: "SwiftHighlightEditor", package: "Swift-Highlight"),
    .product(name: "SwiftHighlightSwiftUI", package: "Swift-Highlight")
]
nativeTests = [.product(name: "SwiftHighlightEditor", package: "Swift-Highlight")]
apps = [.executableTarget(name: "BlockPilotApp", dependencies: ["BlockPilot"])]
#endif

let markdown: [Target.Dependency] = [
    .product(name: "MarkdownSession", package: "Swift-Markdown-Engine"),
    .product(name: "MarkdownSemantics", package: "Swift-Markdown-Engine"),
    .product(name: "MarkdownSessionEditing", package: "Swift-Markdown-Engine"),
    .product(name: "SwiftUIMDEditorCore", package: "Swift-Markdown-Engine")
]

let package = Package(
    name: "BlockPilot",
    platforms: [.macOS(.v27), .iOS(.v27)],
    products: [.library(name: "BlockPilot", targets: ["BlockPilot"])],
    dependencies: [
        .package(name: "Engine", path: "../.."),
        .package(name: "Adapters", path: "../../Adapters"),
        // SessionEditorBackend and the embedding modifiers are pinned here
        // so the reusable adapter keeps its released dependency range.
        .package(url: "https://github.com/ThorFuchs/Swift-Markdown-Engine.git",
                 revision: "671f241bb9b55734bd257dc41cc329e879bd61ac", traits: []),
        .package(url: "https://github.com/ThorFuchs/Swift-Highlight.git",
                 revision: "1cade4c1a9df4d5e6f15b4c175021f97583a121e")
    ],
    targets: [
        .target(name: "BlockPilot", dependencies: [
            .product(name: "CodeEditorSession", package: "Engine")
        ] + markdown + ui),
        .testTarget(name: "BlockPilotTests", dependencies: ["BlockPilot"] + markdown + nativeTests)
    ] + apps
)
