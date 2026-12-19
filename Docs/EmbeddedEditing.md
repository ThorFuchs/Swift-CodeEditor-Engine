# Editing a literal fragment inside Markdown

An editor can display a formula twice in one paragraph. A language server sees
the formula's local text. Only the Markdown host knows which occurrence is
being edited and which bytes still belong to it. This example keeps that
knowledge in the host.

Run the external package from the repository root.

```sh
swift run --package-path Examples/MarkdownPilot MarkdownPilot
```

The pilot uses [Swift-Markdown-Engine at 2f6914e](https://github.com/ThorFuchs/Swift-Markdown-Engine/tree/2f6914e29a1231b3384c0a7ed66d0eeef63e67d9)
with optional traits disabled, and the same in-process math server as the
formula example. Its [manifest](../Examples/MarkdownPilot/Package.swift)
keeps the Markdown dependency entirely in the consumer.

## One writer

```mermaid
sequenceDiagram
    participant H as Host
    participant M as MarkdownSession
    participant E as EditorSession
    participant L as Math LSP
    H->>M: Read revision and exact occurrence
    M-->>H: Original bytes and span
    H->>E: Open literal fragment
    E->>L: Request completion
    L-->>E: Local UTF-16 replacement
    H->>E: Accept once for the current request
    E-->>H: Expanded snippet and local range
    H->>H: Check occurrence and map original bytes
    H->>M: Apply against captured base
    alt Base is current
        M-->>H: New revision and block delta
    else Document changed
        M-->>H: Reject stale edit
    end
```

The host constructs a `SourceFragment` with an identity of its own. In this
example the identity combines a live document instance and an `OccurrenceID`,
which includes the Markdown revision, block ID and ordinal. Keep the document
alive for that identity's lifetime. Use a unique opening ID instead if an
anchor can outlive a document. Always read the current selection and document
revision again before committing. A saved anchor compared with itself cannot
detect an intervening edit.

The host passes the parser's exact span and verifies its delimiters. The
session package knows nothing about dollar signs or Markdown grammar. It
compares the literal bytes with the editor's opening snapshot, including
Unicode spelling and line endings. There is no search for equivalent text.

## Trace and checks

The fixture starts with a UTF-8 BOM, a heading with an umlaut and emoji,
and CRLF line endings. The paragraph contains two identical formulas.
The same characters also occur inside a fenced literal.

| Stage | Expected result |
| --- | --- |
| Markdown parse | Exactly two inline math occurrences in one block |
| Selected fragment | The second `α+\fr`, without its delimiters |
| Server completion | `\frac` for the local UTF-16 range `2..<5` |
| Original bytes | `50..<53`. The alpha takes two UTF-8 bytes and one UTF-16 unit. |
| Snippet expansion | `\frac{}{}` using the existing SwiftHighlight completion implementation |
| Document commit | One changed block. The first formula, surrounding bytes, line endings and fence survive byte for byte. |
| Delayed action | An insertion moves the paragraph. The old fragment rejects the new anchor, and the Markdown writer independently rejects the old base. |

[The first Linux integration run](https://github.com/ThorFuchs/Swift-CodeEditor-Engine/actions/runs/50542591503/job/155953562541)
confirmed the mapping, byte preservation and stale-write checks with Swift-GFM
1.3.0, Swift-Highlight 1.12.0, Swift-LSP 0.5.0 and Swift-Math-Engine 1.0.1.

### Two edit paths

- **An unchanged local snapshot** can project a local replacement through
  `originalRange(for:in:current:)`. This also works for zero-length insertions.
  The caller sends the resulting byte range and replacement to the host writer.
- **A modified local draft** has its own offsets. Use `draft(in:current:)`
  to obtain a whole-slice replacement with the latest local snapshot.
  If the host commit suspends, compare the submitted snapshot with
  `session.isCurrent` before clearing the draft. Keep a newer draft for
  reconciliation. A rejected commit must leave the draft available.

[The block draft check](../Examples/MarkdownPilot/Sources/MarkdownPilot/BlockDraft.swift)
reads the active paragraph from the lazy block plan. The host submits two
local edits as one whole-block replacement. A third edit arrives before
acknowledgement. The check compares the entire updated document with the
expected bytes and verifies that the editor still holds the third edit.
Only after the same block is confirmed with the exact submitted bytes does
the host create a new mapping and submit the third edit against that revision.
A second full byte comparison checks the final result.

### Request and range validity

`LanguageBinding.completionOffer` retains the specific language request
through menu selection. `accept(at:in:)` returns an edit only while the
request is current, and consumes it once. Existing hosts that use the native
editor's own menu can continue to call `completions(at:trigger:)`.

The local conversion accepts Unicode scalar boundaries and rejects negative,
out-of-bounds, overflowing and split-surrogate ranges. The fragment accepts
only an exact contiguous UTF-8 slice. A stripped quote prefix, dedented fence,
normalized newline or decoded entity can require a multi-segment source map.
Such a host must provide its own mapping or edit the original source instead.
This example does not rebase stale edits, parse nested languages or infer
ownership from equal strings.

## Native block editing

The [interactive page](../Examples/MarkdownPilot/Sources/MarkdownPilot/MarkdownApp.swift)
and the headless block check use the same
[host](../Examples/MarkdownPilot/Sources/MarkdownPilot/BlockWorkspace.swift).
Open the example on macOS 27 with the following command.

```sh
swift run --package-path Examples/MarkdownPilot MarkdownPilot --editor
```

| Event | Local state | Document |
| --- | --- | --- |
| Open a block | Create one draft and EditorSession for its exact source. Key the TextKit view by opening UUID. | Select the block by ID and revision. Obtain its source from the block plan. |
| Type or undo | SessionEditor forwards the native range once and reconciles the binding on both storage and delegate notifications. | No write or parse. |
| Apply | Capture matching binding and session bytes. Retire the opening after acknowledgement. | Check document identity, active block, span and revision together on the Markdown actor. Skip a byte-identical write. |
| Type during Apply | Keep the newer local text. Reattach only to the same block with the exact submitted bytes. | Reuse unchanged native preparations. The earlier edit may have changed block structure. |
| Discard | Close the draft and refresh the page. | No write. Leave another selection alone. |

Each inactive row uses its own `NativeBlock.block` **and** `NativeBlock.document`.
A cached row can carry the prepared document of an earlier revision. Source
ranges for edits always come from the current snapshot. Only the active
row mounts a TextKit editor. The small sample eagerly lays out the rows.

Run `swift test --package-path Examples/MarkdownPilot`. The
[native tests](../Examples/MarkdownPilot/Tests/MarkdownPilotTests/NativeBlockTests.swift)
exercise two different hosts.

- The sample window contains two identical paragraphs, a heading and a code
  fence. A native edit after an emoji changes the second paragraph. The test
  checks the complete original byte stream, including BOM and CRLF, before
  and after Apply. It opens the other paragraph in the same window and
  discards a second edit. A second test types while a submitted edit awaits
  acknowledgement. It checks the text view identity, selection, newer draft
  and final source after both writes.
- The existing `MarkdownBlockEditor` accepts a `SessionEditor` through its
  public editor closure. The test exercises edit, native undo, redo, re-edit and
  commit. That model owns its prepared document. It never submits the same
  edit to the sample's MarkdownSession.

This is an in-memory macOS example. Tests drive AppKit editing methods.
Keyboard shortcuts, live input methods, accessibility and scroll performance
still need interactive evaluation. The iOS check compiles the shared adapter.
The sample window and its AppKit tests are macOS-only.
