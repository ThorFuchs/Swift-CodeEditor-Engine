// swift-tools-version: 6.4
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

let package = Package(
    name: "Swift-CodeEditor-Engine",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "CodeEditorSession", targets: ["CodeEditorSession"])
    ],
    targets: [
        .target(name: "CodeEditorSession"),
        .testTarget(name: "CodeEditorSessionTests", dependencies: ["CodeEditorSession"])
    ]
)
