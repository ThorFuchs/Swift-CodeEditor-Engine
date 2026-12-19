// swift-tools-version: 6.4
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

let package = Package(
    name: "FormulaPilot",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    dependencies: [
        .package(name: "Engine", path: "../.."),
        .package(name: "Adapters", path: "../../Adapters"),
        // The example pins an unreleased server. Library clients never resolve it.
        .package(url: "https://github.com/ThorFuchs/Swift-Math-LSP.git",
                 revision: "2d51866202cbac506f5860fcabbe8390113bebfa"),
        .package(url: "https://github.com/ThorFuchs/Swift-Highlight.git", from: "1.12.0"),
        .package(url: "https://github.com/ThorFuchs/Swift-LSP.git", .upToNextMinor(from: "0.5.0")),
        .package(url: "https://github.com/swiftlang/swift-tools-protocols.git", .upToNextMinor(from: "0.0.10"))
    ],
    targets: [
        .executableTarget(name: "FormulaPilot", dependencies: [
            .product(name: "CodeEditorSession", package: "Engine"),
            .product(name: "CodeEditorDiff", package: "Adapters"),
            .product(name: "CodeEditorLSP", package: "Adapters"),
            .product(name: "CodeEditorUI", package: "Adapters", condition: .when(platforms: [.macOS])),
            .product(name: "SwiftMathLSP", package: "Swift-Math-LSP"),
            .product(name: "SwiftLSP", package: "Swift-LSP"),
            .product(name: "LanguageServerProtocol", package: "swift-tools-protocols"),
            .product(name: "SwiftHighlight", package: "Swift-Highlight"),
            .product(name: "SwiftHighlightEditor", package: "Swift-Highlight", condition: .when(platforms: [.macOS])),
            .product(name: "SwiftHighlightSwiftUI", package: "Swift-Highlight", condition: .when(platforms: [.macOS]))
        ])
    ]
)
