// swift-tools-version: 6.4
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

let package = Package(
    name: "FormulaPilot",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    dependencies: [
        .package(name: "Engine", path: "../..", traits: ["UI", "LSP", "Diff"]),
        // Only the examples resolve the math server. Library clients never do.
        .package(url: "https://github.com/ThorFuchs/Swift-Math-LSP.git", .upToNextMinor(from: "0.1.1")),
        .package(url: "https://github.com/ThorFuchs/Swift-Highlight.git", from: "1.12.0"),
        .package(url: "https://github.com/ThorFuchs/Swift-LSP.git", .upToNextMinor(from: "0.5.1")),
        .package(url: "https://github.com/swiftlang/swift-tools-protocols.git", .upToNextMinor(from: "0.0.10"))
    ],
    targets: [
        .executableTarget(name: "FormulaPilot", dependencies: [
            .product(name: "CodeEditorSession", package: "Engine"),
            .product(name: "CodeEditorDiff", package: "Engine"),
            .product(name: "CodeEditorLSP", package: "Engine"),
            .product(name: "CodeEditorUI", package: "Engine", condition: .when(platforms: [.macOS])),
            .product(name: "SwiftMathLSP", package: "Swift-Math-LSP"),
            .product(name: "SwiftLSP", package: "Swift-LSP"),
            .product(name: "LanguageServerProtocol", package: "swift-tools-protocols"),
            .product(name: "SwiftHighlight", package: "Swift-Highlight"),
            .product(name: "SwiftHighlightEditor", package: "Swift-Highlight", condition: .when(platforms: [.macOS])),
            .product(name: "SwiftHighlightSwiftUI", package: "Swift-Highlight", condition: .when(platforms: [.macOS]))
        ])
    ]
)
