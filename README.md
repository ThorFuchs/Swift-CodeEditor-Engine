<!-- swift-banner:start -->
<h1 align="center" id="swift-codeeditor-engine">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Docs/Identity/compact/dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="Docs/Identity/compact/light.svg">
    <img alt="Swift Code Editor Engine" src="Docs/Identity/compact/light.png" width="100%">
  </picture>
</h1>
<!-- swift-banner:end -->

[![CI](https://github.com/ThorFuchs/Swift-CodeEditor-Engine/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/ThorFuchs/Swift-CodeEditor-Engine/actions/workflows/ci.yml)
[![Swift 6.4](https://img.shields.io/badge/Swift-6.4-orange.svg)](https://www.swift.org)
[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)

An architecture spike for sharing a source editing session across native Swift
editors. A session gives asynchronous language requests and change bars a
common notion of **which document is open and which edit is current**.

`CodeEditorSession` uses Swift 6.4 and Foundation. It has no package
dependencies. Three opt-in package traits add the adapters, which use [Swift-Highlight](https://github.com/ThorFuchs/Swift-Highlight),
[Swift-LSP](https://github.com/ThorFuchs/Swift-LSP) and
[Swift-Diff](https://github.com/ThorFuchs/Swift-Diff).

## Try it

Run from the checkout root.

```sh
swift test
swift test --traits UI,LSP,Diff
swift run --package-path Examples/FormulaPilot FormulaPilot
```

The last command starts [Swift-Math-LSP](https://github.com/ThorFuchs/Swift-Math-LSP)
in process and opens two virtual files. It checks `\frac` completion inside a
Markdown formula, the absence of completions in prose, `\sqrt` hover in a
separate KaTeX file, change bars and rejection of an old diff after a rebase.
It exits with a failure if a check fails. No server installation or accounts
are required.

## Try a standalone document

```sh
swift run --package-path Examples/StandalonePilot StandalonePilot
```

A host outside the package opens a temporary file, edits while the language
service starts, completes, hovers, undoes, changes the diff base, saves,
reopens the same URI and finally works without a server. Each check prints
one line. Add `--measure 20000` to a release build for timings on a
generated file, or `--measure-editor 20000` on macOS for the native editor. See [the qualification note](Docs/Qualification.md).

## Try a Markdown block

```sh
swift run --package-path Examples/MarkdownPilot MarkdownPilot
```

[MarkdownPilot](Examples/MarkdownPilot/Sources/MarkdownPilot/Pilot.swift)
opens two identical formulas in a paragraph and a fenced literal. It accepts a
real math completion on the second formula through MarkdownSession, then
moves the paragraph while another completion is pending. A separate block
draft check preserves edits made before the previous submission is acknowledged.
Read [the mapping and ownership rules](Docs/EmbeddedEditing.md).

### Open the block editor on macOS 27

Run the interactive example with Xcode 27.2.

```sh
swift run --package-path Examples/MarkdownPilot MarkdownPilot --editor
```

The first paragraph opens as Markdown source inside the rendered page.
Change **Earth** to **Mars** and adjust the period. Use **Apply** (Command-Return)
to render the paragraph again. Choose **Edit** beside a different block,
make a change and choose **Discard** (Escape). The revision should stay put.
The sample lives in memory. Closing the window discards the document.

Run `swift test --package-path Examples/MarkdownPilot` for the workspace checks.
On macOS this command also hosts the same view in an AppKit window and tests
the [existing MarkdownBlockEditor slot](Docs/EmbeddedEditing.md#native-block-editing).

### Move between native Markdown blocks

With Xcode 27.2 on macOS 27, run the second interactive example.

~~~sh
swift run --package-path Examples/BlockPilot BlockPilotApp
~~~

The opening KaTeX block has a missing closing brace. Hover over `\sqrt`,
type `\fr` to try completion and finish the expression with `}`. Watch the
diagnostic count disappear. Only the body is editable in this mode. Press
Down on the last line to enter the paragraph and again to reach Swift.
Escape and Command-Return apply the draft and leave the row. The explicit
Apply sample above uses Escape to discard. Both samples live in memory.

The [block editor](Examples/BlockPilot) uses Swift Highlight for recognized
code fences and the in-process math server for KaTeX. To also start Xcode's
local SourceKit-LSP when editing a Swift fence, opt in on macOS.

~~~sh
swift run --package-path Examples/BlockPilot BlockPilotApp --sourcekit-lsp
~~~

Try removing `365.25` from the Swift example and then restoring it. The
server sees a virtual snippet without a project. Swift on iOS and other
recognized languages use lexical highlighting. See the [fence rules](Docs/Architecture.md#language-services-in-fenced-blocks)
for fallback behavior and connection lifetime.

~~~sh
swift test --package-path Examples/BlockPilot
BLOCKPILOT_SOURCEKIT_LSP="$(command -v sourcekit-lsp)" swift test --package-path Examples/BlockPilot --filter localSourceKit
~~~

The first command includes math and navigation tests, plus native tests on
macOS. The second requires a toolchain with `sourcekit-lsp` on PATH.

## Try the formula editor

For the interactive sample on macOS 27 with Xcode 27.2, run

```sh
swift run --package-path Examples/FormulaPilot FormulaPilot --editor
```

Hover over `\sqrt` or type `\fr`. The footer shows the caret line and column, and **Select \frac** reveals a range through the selection binding. Edit the expression and choose **Use current
text as base** to clear the change bars. The window is an in-memory example.
Closing it discards the text.

## Share language services between editors

The [language service registry](Docs/Architecture.md#language-service-registry)
in CodeEditorLSP selects host-provided servers for standalone documents and
embedded fences independently. The same Typst profile recognizes a
`.typ` file and a `typst` or `typ` fence. The samples include Typst syntax.
A host can supply an initialized Typst session to enable language features.
No Typst compiler or application dependency is added here.

FormulaPilot shares one real math connection across two documents. After
closing the Markdown document it queries the remaining KaTeX document.
BlockPilot creates a fresh server for each visible math opening and can
accept a custom registry through `BlockPage(document:registry:)`.

## Choose a product

One package URL serves every product. Enable a trait for each adapter you use.

| Product | Trait | Used for |
| --- | --- | --- |
| `CodeEditorSession` | none | Source snapshots, literal fragments, startup reconciliation, request validity and comparison bases |
| `CodeEditorUI` | `UI` | SwiftUI binding to the existing TextKit 2 editor on macOS and iOS 27 |
| `CodeEditorLSP` | `LSP` | Resolve languages, manage individual document bindings and borrow or own Swift-LSP connections |
| `CodeEditorDiff` | `Diff` | Change bars computed against an explicit base |

```swift
// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "MyEditor",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    dependencies: [
        // Pin a revision until a release is tagged.
        .package(url: "https://github.com/ThorFuchs/Swift-CodeEditor-Engine.git",
                 revision: "<commit>", traits: ["UI", "LSP"])
    ],
    targets: [
        .target(name: "MyEditor", dependencies: [
            .product(name: "CodeEditorSession", package: "Swift-CodeEditor-Engine"),
            .product(name: "CodeEditorUI", package: "Swift-CodeEditor-Engine"),
            .product(name: "CodeEditorLSP", package: "Swift-CodeEditor-Engine")
        ])
    ]
)
```

Without traits a client resolves no other package. A product whose trait is
off still imports, but its types are marked unavailable with the name of the
missing trait. If several packages in one application use the engine, list
the union of their traits in the application's own dependency. SwiftPM 6.4
otherwise fails to resolve the graph. See
[distribution](Docs/Architecture.md#distribution) for the qualification.
Clients rendering static snippets can continue to import SwiftHighlight directly.

## Own the session in the host

```swift
import CodeEditorSession

@MainActor
func editExample() async throws {
    let session = EditorSession(uri: "file:///sample.swift", text: "let x = 1")
    session.setComparisonBase(session.source.text)
    let before = session.source
    try session.replace(with: "let x = 2")
    assert(!session.isCurrent(before))
    try await session.close()
}
```

For an attached editor, pass the host binding and session to `SessionEditor`.
It reports native edits. Avoid forwarding those same edits a second time.
Keep the session through view reconstruction. Stop the language service on
a provider change and close the session on document retirement.

See the [architecture checkpoint](Docs/Architecture.md) for lifetimes,
dependencies, tested scenarios and limits.
