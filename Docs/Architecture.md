# Architecture checkpoint • source sessions

**Status** Experimental. The scope is a host-driven source session, a native
input bridge and two optional integrations. The pilot makes no downstream
migration or release decision.

## Boundaries

| Owner | State and operations |
| --- | --- |
| Host | Authoritative text binding, URI assignment, file and project access, connection creation and shutdown, comparison base selection, save and publish |
| EditorSession | Immutable values of the host text, opening identity, monotonic edit revision, one language binding, current request IDs and comparison base identity |
| Native editor | TextKit layout, IME composition, undo, selection, scrolling, lexical highlighting |
| Language provider | Document synchronization, versioning, protocol, transport, feature translation |
| Diff provider | Line comparison and conversion to editor decorations |

One session represents one open source. An application can share a connection
between sessions for different URIs. The application must serialize the final
close and reopen of the same URI on that connection. Each binding is exclusive
to one session. A host that embeds a fragment must also validate the mapping
back to the outer document before applying a change.

### Product dependencies

Arrows point from consumer to provider. The diagram shows direct product
uses grouped by function. The package manifests list all dependencies.

```mermaid
flowchart TD
    P["FormulaPilot"] --> U["CodeEditorUI"]
    P --> L["CodeEditorLSP"]
    P --> D["CodeEditorDiff"]
    P --> M["SwiftMathLSP"]
    U --> C["CodeEditorSession"]
    L --> C
    D --> C
    U --> H["SwiftHighlightEditor"]
    L --> E["SwiftLSPEditor"]
    E --> H
    L --> S["SwiftLSP"]
    M --> S
    D --> F["SwiftDiff and SwiftDiffHighlight"]
```

The SwiftPM boundary is intentional. Resolving the root alone requires no
third-party packages. Resolving `Adapters` can fetch dependencies for all
three products. Importing one product does not imply that every resolved
target is linked. The native editor and its package-scoped rendering APIs
stay in Swift-Highlight. Only the external consumers pin the unreleased math server. The two Markdown
pilots import the Markdown session and semantics products.

## One edit through the system

1. The host opens `article.md` with `Area $x$` and keeps the text as the diff
   base. A second session opens `formula.katex` on the same connection.
2. The edit replaces `x` with `\fr`. The post-edit UTF-16 range begins at 6
   and has length 3. The length delta is 2. Swift-LSP therefore replaces one
   old unit. Only the article advances to revision 1.
3. The language binding asks for completion at offset 9. SwiftLSPEditor
   orders and flushes prior edits. The server offers `\frac` over `6..<9`.
   The same request inside prose returns no candidates. The independent
   formula still supplies `\sqrt` hover.
4. A comparison of the article to its original base marks line 1. Accepting
   the current text as a new base invalidates the first comparison without
   restarting the language server.

## Embedded sources

A [second external client](EmbeddedEditing.md) runs alongside FormulaPilot.
It maps one literal occurrence from an immutable Markdown revision into an
editor session. The Markdown actor remains the only writer of document bytes in this path.
On macOS the [interactive pilot](EmbeddedEditing.md#native-block-editing)
places one SessionEditor among native MarkdownView rows. The host scopes its
binding to one opening, coordinates Apply and Discard, and keeps newer drafts.
A separate compatibility test injects the editor into SwiftUIMDEditor. Its
current model already has its own commit queue, so that test uses the model
as its sole writer.
The generic `SourceFragment` in the session package has no Markdown, GFM
or LSP dependencies.

There are two distinct validity checks. A `CompletionOffer` verifies the
request again when the host accepts an item. A fragment verifies the host's
current anchor before projecting a local UTF-16 range into original bytes.
The host submits that range against its captured base revision. This last
check closes the gap between local validation and the asynchronous write.

### Continuous block navigation

[BlockPilot](../Examples/BlockPilot) exercises a newer integration point than
the separate compatibility test above. The pilot pins
[MarkdownSessionEditing](https://github.com/ThorFuchs/Swift-Markdown-Engine/tree/671f241bb9b55734bd257dc41cc329e879bd61ac)
and [SwiftHighlightEditor](https://github.com/ThorFuchs/Swift-Highlight/tree/1cade4c1a9df4d5e6f15b4c175021f97583a121e)
in its own SwiftPM manifest. The other packages keep their original dependencies.

| Owner | Responsibility |
| --- | --- |
| MarkdownBlockEditorModel | Focus, continuous caret policy, active draft and ordered commits |
| SessionEditorBackend | Translate prepared ranges and line endings, submit a revision-checked edit to MarkdownSession |
| BlockOpening | Bind one editor to one row and caret generation. Ignore late writes, including a return to the same block |
| SwiftHighlightEditor | TextKit layout, marked text, one-shot focus and macOS boundary events |

The active row fits its contents. A new caret request carries the destination
column in UTF-16. The pilot uses the navigator's line clamp and backs up to a
complete character if the column falls inside a grapheme. The host forwards
a boundary once. It does not submit another source edit after navigation.

The AppKit test invokes the native text input and movement methods. The iOS
test hosts the same SwiftUI page in a UIWindow, composes text through UIKit
and asks the model to change blocks. The pinned UIKit editor has no hardware
boundary callback. Both tests inspect the bytes owned by MarkdownSession.
They simulate marked text. A human using a system keyboard, candidate panel,
dictation or VoiceOver is a separate test. The editing backend inherits the
model's Swift String comparison for dirty drafts, so normalization-only
changes are outside this pilot's byte-preservation guarantee.

### Language services in fenced blocks

The Markdown parser identifies code. BlockPilot requires a closed,
unindented fence with a recognized language, a matching draft and a literal
that agrees byte for byte with the prepared body. An ambiguous opening,
unknown tag, extra metadata or a specialized diagram stays in the full
Markdown editor. The pilot has no language picker.

The opening owns a virtual URI and a body-local UTF-16 coordinate space.
The last newline before the closing marker belongs to the envelope.
The host rebuilds the draft using its original tag, marker and whitespace.
If a pasted line could close the block, the host lengthens the delimiters
just enough to contain it. Undo within the same opening restores their
original widths. SessionEditorBackend remains the sole document writer.

Swift Highlight supplies lexical syntax. The host routes KaTeX to the
in-process math server. On macOS an explicit flag enables a local
SourceKit-LSP process for Swift. The host fixes the executable and arguments.
A fence cannot select a command. Each visible active row starts its own
connection without a workspace. Disappearance cancels the service, and
reappearance waits for teardown before attaching again. Connection failure
leaves lexical editing available.

CodeEditorLSP uses Swift-LSP's EditorDocumentClient to synchronize text and
translate ranges. Each edit or close clears the previous feedback. A nil
`diagnosticSource` means pending or offline. A populated snapshot identifies
the local source when Swift-LSP delivered diagnostics, including an empty
report. Swift-LSP checks versions when the server supplies them. A server
that omits versions cannot prove which revision it analyzed. The host checks
the active opening again before returning requests to the native editor.

## Invariants

- The opening ID changes even when a URI is reused. Every reported edit
  advances the revision, including undo and canonically equivalent strings.
  A snapshot holds a Swift string value. It is not a second editable buffer.
- The service opens one explicit snapshot. While it opens, edits update
  the session. On success a single full-range replacement catches up from
  that original snapshot before new requests are admitted. A shrink from
  `abcde` to `abc` has a delta of −2. The old range has length 5.
- A session serializes open and close. A stopped service cannot become ready
  after its open completes. A provider must finish opening or report failure.
  Transport timeouts and process lifetime belong to the host.
- A request captures its source and a per-kind ID. Another request of the
  same kind supersedes it. Edits and service stops invalidate all requests.
  Cursor-only moves should call `invalidateRequests()` if the host does not
  issue a replacement request. The sample invalidates on view disappearance.
- Native ranges are post-edit UTF-16 ranges for a single contiguous edit.
  Callers must provide accurate ranges. Omit the range on bulk replacement.
  The adapter delegates LSP line mapping to Swift-LSP.
- The comparison base has its own identity. Compute on a worker and check
  again on the main actor immediately before display. A host can retain
  highlighted lines independently of the diff markers.

### Observed on the first Linux integration run

The [external client on Swift 6.4](https://github.com/ThorFuchs/Swift-CodeEditor-Engine/actions/runs/50539577419/job/155944122841)
resolved Swift-Highlight 1.12.0, Swift-LSP 0.5.0, Swift-Diff 0.4.0,
Swift-JSON 1.14.0, swift-tools-protocols 0.0.10 and Swift-Math-Engine 1.0.1.
Swift-Math-LSP was pinned to
[2d51866](https://github.com/ThorFuchs/Swift-Math-LSP/commit/2d51866202cbac506f5860fcabbe8390113bebfa).
The driver confirmed the completion range, prose exclusion, hover and stale
comparison rejection described above. These checks cover source editing.
They do not render a formula or exercise a project's file permissions.

## How to verify

| Command from the repository root | Evidence |
| --- | --- |
| `swift package show-dependencies --format json` | Empty root dependency set |
| `swift test` | Controlled delayed open, close races, retry, revision and cursor invalidation, Unicode and all 289 length pairs from 0 through 16 |
| `swift test --package-path Adapters` | Real Swift-LSP transport with a deterministic test server, two URIs, delayed hover, Swift-Diff and headless highlighting |
| `swift test --package-path Examples/BlockPilot` | Navigation, stale writes, fence round trips, real math diagnostics, semantic tokens, completion and hover. Native TextKit on macOS |
| `BLOCKPILOT_SOURCEKIT_LSP="$(command -v sourcekit-lsp)" swift test --package-path Examples/BlockPilot --filter localSourceKit` | Linux or macOS with SourceKit-LSP on PATH. Report and clear a Swift error |
| Xcode, BlockPilot-Package scheme, iOS 27 iPhone simulator | UIKit edits, final bytes, block switch, discard and native math feedback |
| Same adapter suite on macOS 27 | A hosted SwiftUI editor receives a native text edit and updates both host and session |
| `swift test --package-path Examples/MarkdownPilot` | Portable workspace checks and, on macOS 27, a hosted edit, block switch, discard and native undo |
| `swift run --package-path Examples/MarkdownPilot MarkdownPilot` | MarkdownSession, math completion, exact byte preservation, stale base and whole-block draft |
| `swift run --package-path Examples/FormulaPilot FormulaPilot` | Real math provider and two virtual documents, with no GUI requirement |
| `cd Adapters && xcodebuild -scheme CodeEditorUI -destination 'generic/platform=iOS Simulator' build` | iOS Simulator compilation only |

The test echo server uses the same clients as the real provider. It deliberately
holds a hover while the host changes the text and restores its previous bytes.
The response must be discarded even though string equality would accept it.

## Still open

The sample covers hover, completion, definitions at the API boundary, and diff
decorations. Unversioned diagnostic provenance, fixes, multi-view selection, non-contiguous source
maps and a general server registry are outside this spike. No app repository
is required. Measure large-document edits and IME behavior in a real host before
choosing a release layout. A release must decide how to distribute the adapters
by URL without forcing their dependency graph on small clients.
