// swift-tools-version: 6.4
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

// A host outside the engine package. It consumes the engine with two traits,
// owns the file and the server, and checks one standalone document end to end.
let package = Package(
    name: "StandalonePilot",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    dependencies: [
        .package(name: "Engine", path: "../..", traits: ["LSP", "Diff"]),
        .package(url: "https://github.com/ThorFuchs/Swift-Math-LSP.git", .upToNextMinor(from: "0.1.1")),
        .package(url: "https://github.com/ThorFuchs/Swift-Highlight.git", from: "1.12.0"),
        .package(url: "https://github.com/ThorFuchs/Swift-LSP.git", .upToNextMinor(from: "0.5.1")),
        .package(url: "https://github.com/swiftlang/swift-tools-protocols.git", .upToNextMinor(from: "0.0.10"))
    ],
    targets: [
        .executableTarget(name: "StandalonePilot", dependencies: [
            .product(name: "CodeEditorSession", package: "Engine"),
            .product(name: "CodeEditorDiff", package: "Engine"),
            .product(name: "CodeEditorLSP", package: "Engine"),
            .product(name: "SwiftMathLSP", package: "Swift-Math-LSP"),
            .product(name: "SwiftLSP", package: "Swift-LSP"),
            .product(name: "LanguageServerProtocol", package: "swift-tools-protocols"),
            .product(name: "SwiftHighlight", package: "Swift-Highlight")
        ])
    ]
)
