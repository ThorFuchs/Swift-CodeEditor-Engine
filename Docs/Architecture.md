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

The trait boundary is intentional. Resolving the package without traits
requires no third-party packages. Each trait adds only the dependencies of
its adapter. Importing one product does not imply that every resolved
target is linked. The native editor and its package-scoped rendering APIs
stay in Swift-Highlight. Only the external consumers resolve the math server. The two Markdown
pilots import the Markdown session and semantics products.

## Distribution

Until December 2026 the adapters lived in a nested `Adapters` package that
depended on its parent by path. SwiftPM cannot address a nested package by
URL, so an application needed a sibling checkout. The adapters are now
targets of the root package behind the traits `UI`, `LSP` and `Diff`.
No trait is enabled by default. Product names, module names and public
APIs are unchanged.

| Option | Core-only client | Adapter client by URL | Cost |
| --- | --- | --- | --- |
| Nested `Adapters` package | No extra packages | Impossible without a local checkout | Two manifests and path overrides |
| One package, trait per adapter (chosen) | No extra packages, verified | One URL, select products and traits | Trait guards in sources and tests. Unions must be stated by the application |
| A separate adapter repository | No extra packages | Works | Out of scope: a new repository and release process |

Every adapter source file is wrapped in `#if <trait>`. With the trait off
the module still exists and declares the main public types as unavailable,
so `LanguageBinding` reports "Enable the "LSP" trait of
Swift-CodeEditor-Engine" instead of "cannot find type". Test files carry the
same guards. Run `swift test --traits UI,LSP,Diff` for the full suite.

`Scripts/qualify-consumers.sh <URL> <revision>` creates clean external
clients and reports, for each, what resolved and which engine modules were
linked. CI runs it against the pull request's head commit by URL. With
Swift 6.4.3 on Linux, by URL at commit 32ecb47, the result was:

| Client | Traits | Resolved repositories | Engine modules linked |
| --- | --- | --- | --- |
| Core | none | none | CodeEditorSession |
| UI | `UI` | swift-highlight, swift-json | CodeEditorSession, CodeEditorUI (empty on Linux) |
| Diff | `Diff` | swift-diff, swift-highlight, swift-json | CodeEditorDiff, CodeEditorSession |
| LSP | `LSP` | swift-highlight, swift-json, swift-lsp, swift-tools-protocols | CodeEditorLSP, CodeEditorSession |
| All | `UI`, `LSP`, `Diff` | all of the above | all four |
| Shared | `Diff` and `LSP` from two library packages | as All without UI | CodeEditorDiff, CodeEditorLSP, CodeEditorSession |

The Shared graph contains two library packages. One enables `Diff`, the
other `LSP`, and both pass the same `EditorSession` type. SwiftPM 6.4.3
resolves trait-gated dependencies from only one requester in this graph,
by URL and by path, and fails with "exhausted attempts to resolve the dependencies graph". It
succeeds when the application lists the engine with the union of traits.
The script uses that workaround and the README documents it.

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

Swift Highlight supplies lexical syntax. The sample registers an in-process
server for KaTeX. On macOS an explicit flag enables local SourceKit-LSP
for Swift. The host fixes the executable and arguments. A fence cannot select
a command. These two providers start fresh connections without a workspace.
Connection failure leaves lexical editing available.

CodeEditorLSP uses Swift-LSP's EditorDocumentClient to synchronize text and
translate ranges. Each edit or close clears the previous feedback. See
[diagnostic provenance](#diagnostic-provenance) for what a delivered report
proves. The host checks the active opening again before returning requests
to the native editor.

### Diagnostic provenance

`LanguageBinding.diagnosticReport` holds the latest `DiagnosticReport`
while its `source` is still the session's current source. Nil means
pending, offline or superseded. An empty report means the server found
no problems. `diagnostics` and `diagnosticSource` read the same report.

| Server report | Swift-LSP 0.5.1 | Engine result |
| --- | --- | --- |
| Version equals the synchronized version | Delivered | Report for the current source, `isVersionConfirmed == false` |
| Older or newer version | Dropped, even when the bytes are equal | No report |
| No version | Delivered while the editor still has the synchronized text | Report for the current source, `isVersionConfirmed == false` |
| Any report for an earlier opening of the URI | Replayed at reopen before this change | Removed from the shared store at open and close |

Swift-LSP restarts document versions at 1 for each didOpen. Its
`DiagnosticsStore` keeps entries after didClose. A reopened URI with the
same text therefore inherited the previous opening's report. The binding
now removes the URI's entry before didOpen and after didClose. The host
still serializes openings of one URI on a shared connection.

A report without a version cannot prove which bytes the server analyzed.
The `onDiagnostics` callback does not say whether a version was present,
so the engine treats every report as provisional:

- Show it as current feedback for `report.source`. Clear it on the next edit.
- Never derive an edit, fix or rename from a report. Request a fresh,
  revision-checked result and verify it with `EditorSession` before applying.
- A host that captured a snapshot earlier must check `session.isCurrent`
  before it uses any range. An edit followed by undo restores equal bytes
  but a new revision.

An unversioned publish that is still in flight across a close and reopen
of identical text can still arrive after the reopen. It lands on equal
bytes and remains provisional.

The smallest upstream addition that removes this uncertainty is a second
callback on `EditorDocumentClient` that passes the checked version.

```swift
public struct DiagnosticDelivery: Sendable {
    public let diagnostics: [CodeDiagnostic]
    /// The version the server named, or nil if it omitted one.
    public let serverVersion: Int?
    /// The synchronized version whose text the diagnostics were mapped to.
    public let documentVersion: Int
}
public var onDiagnosticDelivery: (DiagnosticDelivery) -> Void
```

With it the engine sets `isVersionConfirmed` when `serverVersion` is
present. Existing clients keep using `onDiagnostics`. Until that release
the engine stays on the conservative policy above.

## Language service registry

`LanguageServiceRegistry` is a host-owned value in CodeEditorLSP. It starts
empty. A host maps a wire language and scope to one provider. Calling
`setProvider` again replaces that entry, or removes it with nil. A resolved
route captures the selection for one opening. Looking up a route never
starts a server. File detection, sandbox permissions, workspace roots and
access to executable tools remain with the host.

| Input | Swift Highlight | LSP identifier | Suffix | Sample policy |
| --- | --- | --- | --- | --- |
| `katex`, also `math` and `tex-math` in fences | latex | katex | katex | In-process math server |
| `md` file | markdown | markdown | md | Math regions in FormulaPilot |
| `swift` | swift | swift | swift | Opt-in SourceKit-LSP for macOS fences |
| `typ`, `typst` | typst | typst | typ | Syntax until a host supplies a server |
| `objectivec` | objectivec | objective-c | m | Host can supply a project server |
| Other registered grammars such as `js` | canonical name | canonical name | canonical name | Syntax until explicitly registered |

Use `.language` for a language already detected by the host, `.fileExtension`
for a simple suffix and `.fence` for a parser-approved token. Document and
fence registrations do not inherit from each other. An unknown input
returns nil. For Markdown, CodeFence retains the parser's admission rules.

### Connection ownership

- **Fresh.** A `LanguageServiceProvider(name:request:connect:)` closure returns
  a fresh Swift-LSP connection for the URI. The adapter starts its transport
  if necessary, observes diagnostics, initializes it and shuts it down after
  the document closes. CodeDocs can supply its process or helper transport
  and a workspace-specific initialize request from its existing controller.
- **Shared.** A host that already owns an initialized connection supplies
  its negotiated capabilities and the same diagnostics store. Each binding
  sends didOpen and didClose for one URI. The host controls server shutdown
  and serializes access to each URI. A server limited to a single document
  needs a dedicated instance for each independent source.

For example, a TypstDocs host can use its existing `LanguageSession` with
a standalone editor. The app retains the session, preview and project.
Register it only for the document that owns this URI. A host embedding
a new snippet must supply an independent session for that snippet when
the server is in single-document mode.

```swift
let typst = LanguageServiceProvider(
    name: "Typst", sharing: host.connection,
    capabilities: host.capabilities, diagnostics: host.diagnostics
)
var services = LanguageServiceRegistry()
services.setProvider(typst, for: Language(rawValue: "typst"), in: .document)
let route = services.resolve(.fileExtension("typ"))
let service = DocumentLanguageService(session: editor, route: route)
```

Keep the service with the opening and call `await service.run()` in the
view task. A subsequent appearance waits for the previous binding to close.
Use `route.withBinding(to:perform:)` for a bounded operation. FormulaPilot
demonstrates both lifetimes. The shared Typst test uses the real Swift-LSP
codec and an echo handler. It checks routing and connection ownership.
The actual Typst server and the CodeDocs helper remain in their host apps.

## Selection and cursor state

`SessionEditor(text:selection:language:session:)` passes a host
`Binding<TextSelection?>` to Swift Highlight's `CodeEditor`. The existing
initializer is unchanged. Indices refer to the bound text. Cursor, focus,
undo manager and marked text stay with TextKit. Each view keeps its own
selection, so two views of different sources never share a caret.

A selection change never creates a revision. It invalidates
cursor-dependent requests when the cursor moves at an unchanged revision
or when the host sets a selection, for example to reveal a search result.
The editor publishes its caret one run loop turn after an edit. That
publication does not invalidate a completion request that was started for
the new text. Key the view by opening when the host reopens a URI. A
closed session ignores late callbacks from its earlier view.

## Several views of one source

A host keeps one `EditorSession` per open source and one `EditorView`
per native view of it, from `session.makeView()`. Pass the view to
`SessionEditor(text:selection:language:session:view:)` and bind every view
to the same text. Text and revision are shared. Selection, focus and
requests are not.

- An edit in any view creates exactly one revision and one service edit.
  The other views only display the new bytes: `SessionEditor` does not report
  text that already equals the session's text.
- A request begun with `EditorView.begin`, or through `LanguageBinding`
  methods that take `in: view`, supersedes only that view's request of the
  same kind. A cursor move in one view leaves another view's completion alone.
- Swift Highlight has no focus callback. A host that tracks focus calls
  `EditorView.focusChanged()`. Requests begun before the change are
  rejected, even for the same offset.
- `EditorView.detach()` removes a closed view. Its requests end, the other
  views keep theirs. Closing the session detaches every view.

## Completion identity

A menu filters, ranks and merges server rows with local words, so neither
a row number nor a label identifies a candidate. `CompletionOffer.entries`
gives each server candidate an `Entry` whose ID names the offer and the
index in the server's order. Keep that entry with the row. `accept(_:in:)`
accepts only an unchanged entry of this offer while its request is still
current, and at most once.

The result is an `Acceptance`: range, expanded replacement, snippet stops
in the new text, the characters the range held when the server answered,
and the revision. Swift Highlight expands the snippet here, once. Apply it
natively without expanding again:

```swift
guard let accepted = offer.accept(entry, in: session) else { return }
// Right before the native edit:
guard accepted.isCurrent(in: session) else { return }
replacement = CodeTextReplacement(range: accepted.range, with: accepted.replacement,
                                  expecting: accepted.expectedText, actionName: "Completion")
// .codeTextReplacement(replacement) on the view that asked; then select accepted.stops.first
```

The native replacement is one undo step and reaches the session as one
revision. If the range no longer holds `expectedText`, Swift Highlight
replaces nothing: no revision, no service edit, no undo step. The revision
check catches an equal word that moved. The two checks together keep a
stale reply from overwriting a suffix ([Swift-Highlight #43](https://github.com/ThorFuchs/Swift-Highlight/issues/43)).
Swift Highlight's own completion menu inserts through its controller, which
the engine does not see. The menu's apply-time guard and the AppKit undo
crash after snippet insertion ([#42](https://github.com/ThorFuchs/Swift-Highlight/issues/42))
belong to Swift Highlight.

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
- A request captures its source, view and a per-kind ID. Another request
  of the same kind and view supersedes it. Edits and service stops invalidate all requests.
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

The pilots now require Swift-Math-LSP 0.1.1 and Swift-LSP 0.5.1. With
Swift 6.4.3 on Linux, FormulaPilot resolved Swift-Math-LSP 0.1.1,
Swift-LSP 0.5.1, Swift-Highlight 1.14.0, Swift-Diff 0.4.0 and
Swift-Math-Engine 1.0.1. CI prints the resolved graph before it runs the pilot.

## How to verify

| Command from the repository root | Evidence |
| --- | --- |
| `swift test` | Controlled delayed open, close races, retry, revision and cursor invalidation, Unicode and all 289 length pairs from 0 through 16. Per-view requests, focus and detach |
| `swift test --traits UI,LSP,Diff` | Real Swift-LSP transport with a deterministic test server, two URIs, delayed hover, Swift-Diff and headless highlighting. Diagnostics with current, stale and absent versions across edit, undo and reopen. Integer positions at line 10, character 200. Cancellation of an owned connection, a lost server and a removed provider. Completion identity through a filtered and merged menu, single acceptance, stale offers after cursor, focus, restart, undo and reopen, a moved equal word, Unicode ranges, snippet stops and veto. A held completion reply after Backspace leaves `!` intact |
| `swift test --package-path Examples/BlockPilot` | Navigation, stale writes, fence round trips, real math diagnostics, semantic tokens, completion and hover. Native TextKit on macOS |
| `BLOCKPILOT_SOURCEKIT_LSP="$(command -v sourcekit-lsp)" swift test --package-path Examples/BlockPilot --filter localSourceKit` | Linux or macOS with SourceKit-LSP on PATH. Report and clear a Swift error |
| Xcode, BlockPilot-Package scheme, iOS 27 iPhone simulator | UIKit edits, final bytes, block switch, discard and native math feedback |
| Same adapter suite on macOS 27 | A hosted SwiftUI editor receives a native text edit and updates both host and session. Selection in both directions across a non-BMP character and a combining sequence, edit, undo, redo and reveal, two independent views, marked text, focus change and reopening the same URI. Two views of one session with exactly one revision per edit, undo and redo, and per-view requests. Native completion acceptance as one undo step, and a veto that changes nothing |
| `swift test --package-path Examples/MarkdownPilot` | Portable workspace checks and, on macOS 27, a hosted edit, block switch, discard and native undo |
| `swift run --package-path Examples/MarkdownPilot MarkdownPilot` | MarkdownSession, math completion, exact byte preservation, stale base and whole-block draft |
| `swift run --package-path Examples/FormulaPilot FormulaPilot` | Real math provider (Swift-Math-LSP 0.1.1 on Swift-LSP 0.5.1) and three virtual documents, including hover at line 10, character 200 and an empty provisional report. No GUI requirement |
| `cd Examples/BlockPilot && xcodebuild -scheme BlockPilot -destination 'generic/platform=iOS Simulator' build` | iOS Simulator compilation of CodeEditorUI with the `UI` trait |
| `swift package show-dependencies` | No external dependencies without traits |
| `Scripts/qualify-consumers.sh <URL> <revision>` | Five clean external clients and one shared graph, resolved repositories and linked modules |

The test echo server uses the same clients as the real provider. It deliberately
holds a hover while the host changes the text and restores its previous bytes.
The response must be discarded even though string equality would accept it.

The end-to-end evidence for standalone documents and embedded blocks,
timings and accessibility checks are collected in [Qualification](Qualification.md).

## Still open

The sample covers hover, completion, definitions at the API boundary, and diff
decorations. Confirmed diagnostic versions need the upstream callback described
under [diagnostic provenance](#diagnostic-provenance). Fixes,
non-contiguous source maps and automatic server discovery are outside this spike. No app repository
is required. TextKit layout of large documents, live input methods and
VoiceOver still need a real host. See [Qualification](Qualification.md). A release must decide on a tag and version policy. The
traits already keep the adapters' dependency graph away from small clients.
