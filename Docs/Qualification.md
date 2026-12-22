# Qualification • standalone documents and embedded blocks

This note collects the executable evidence for issue #8. Each path has one
command sequence. Native and protocol-only results are listed separately.
Automated checks are separate from the manual checks that are still open.

## Standalone document

```sh
swift run --package-path Examples/StandalonePilot StandalonePilot
```

[StandalonePilot](../Examples/StandalonePilot) is a host outside the
engine package. It enables the `LSP` and `Diff` traits, owns a temporary
file, creates a fresh in-process Swift-Math-LSP server for each opening and
saves the result itself. The engine never touches the file.

| Step | Checked property |
| --- | --- |
| Open `notes.katex` from disk | Route by suffix to the host's provider, comparison base from the file |
| Hold didOpen and edit twice | Session stays `.starting`, revision 2. Startup catches up with the latest bytes |
| Completion at the end | The server offers `\frac` over 11..<14 of the latest text |
| Cursor move in another view | The reply of the asking view stays current |
| Cursor move in the asking view | `selectionChanged()` rejects the pending reply. SessionEditor does this for native selection changes |
| Accept a fresh completion by entry | An entry of the earlier offer is rejected. The acceptance matches the current revision and characters. Applied once, one revision. A second accept returns nil |
| Hover | `\sqrt` on the current revision |
| Base change while a diff is pending | The late change bars are rejected |
| Undo | Earlier bytes at a new revision. Replies for the undone revision are rejected |
| Change bars | Line 1 marked. The host's highlighted line survives |
| Diagnostics | Report for the current source, provisional (see [diagnostic provenance](Architecture.md#diagnostic-provenance)) |
| Save, close | The file holds the latest bytes. The closed binding answers nothing |
| Reopen the same URI | New opening. Change bars and edits of the earlier opening are rejected. Hover works |
| No server | Status `unavailable`. Editing and change bars continue |

The native half of this path runs in the adapter suite on macOS 27
(`swift test --traits UI,LSP,Diff`): selection in both directions, edit,
undo, redo, two views, marked text, focus and reopening the same URI in
`SelectionTests` and `NativeEditorTests`. `MultiViewTests` hosts two views of
one session: one revision per edit, undo and redo, per-view requests, native
completion acceptance as one undo step and a veto that changes nothing.

## Embedded Markdown block

```sh
swift run --package-path Examples/MarkdownPilot MarkdownPilot
swift test --package-path Examples/MarkdownPilot
BLOCKPILOT_SOURCEKIT_LSP="$(command -v sourcekit-lsp)" swift test --package-path Examples/BlockPilot
```

The Markdown fixture has a BOM, CRLF, an umlaut, an emoji and two identical
formulas. Only the second occurrence is committed, through MarkdownSession
as the only writer. Neighbouring bytes, line endings and the fence are
compared byte for byte. A stale base and a moved paragraph are rejected.
BlockPilot covers fenced code with a delimiter in pasted content, discard,
full-source fallback for ambiguous fences, live math feedback and, where
SourceKit-LSP is installed, a Swift diagnostic that is reported and cleared.
See [embedded editing](EmbeddedEditing.md) and the
[architecture](Architecture.md#language-services-in-fenced-blocks).

On macOS 27 and the iOS 27 simulator the BlockPilot tests drive the real
TextKit view in AppKit and UIKit. CI runs both. The core and the Markdown
engine remain separately importable: `CodeEditorSession` resolves no package.

## Runner selection

Linux runs the session, adapter, external consumer and Markdown checks on every
CI event. A small Linux job compares the tested tree with the pull request base
or the previous push. Changes confined to prose in `Docs`, the compact banner
and the root README or agent notes skip the Apple job. Fixtures, source,
manifests, scripts and workflow changes retain the macOS and iOS checks.
A manual run always exercises both platforms.

## Responsiveness

```sh
swift build -c release --package-path Examples/StandalonePilot
Examples/StandalonePilot/.build/release/StandalonePilot --measure 20000
```

The generator writes `lines` KaTeX lines. Edit positions follow a fixed
stride, so runs are repeatable. Linux x86_64, 4 cores, Swift 6.4.3,
release build, December 2026:

| Operation | 500 lines, 20 KB median / max ms | 20 000 lines, 847 KB median / p95 / max ms |
| --- | ---: | ---: |
| Host string edit, for scale | 0.07 / 0.19 | 3.6 / 4.1 / 5.6 |
| `EditorSession.replace`, offline | < 0.01 / 0.02 | < 0.01 / 0.10 / 0.20 |
| UTF-16 to UTF-8 range at the end | < 0.01 / < 0.01 | < 0.01 / < 0.01 / 0.03 |
| `ChangeBars` after 200 edits, worker | 1.1 / 1.5 | 63 / 63 / 64 |
| `EditorSession.replace`, service ready | 0.03 / 0.07 | 0.06 / 0.07 / 0.15 |
| Edit flushed and hover answered | 13 / 327 | 542 / 557 / 828 |
| Longest main-actor gap during the hovers | 4.0 | 4.2 |

The engine's own work on the main actor stays below a quarter of a
millisecond on the large file. The main actor never stalled longer than
about 4 ms during 50 round trips. The round trip is dominated by the math
server reanalyzing the whole document, which happens off the main actor.
`ChangeBars` must run on a worker for large files, as the API intends. The
CI job writes the same table for each run into its summary.

Not measured: TextKit layout and scrolling of a large document, typing
latency in a real window and memory. These need Instruments on a Mac.

## Accessibility and input

| Check | How | Status |
| --- | --- | --- |
| Text area role, value, selected range and selected text | `keyboardNavigationAndAccessibilityExposeTheSameState` on macOS 27 | Automated |
| Arrow keys over a surrogate pair and a combining sequence, line end, word selection | Same test | Automated |
| Focus leaves and returns without changing text or selection | Same test and `markedTextReopeningAndAMissingServiceKeepEditing` | Automated |
| Marked text through `setMarkedText` and `insertText` | AppKit and UIKit tests | Automated, simulated input |
| VoiceOver reading, rotor and announcements | VoiceOver on macOS and iOS | Manual, open |
| Live input methods, candidate window, dictation | System keyboard | Manual, open |
| Hardware keyboard on iPad, physical devices | Device | Manual, open |
| Completion and hover menus with the keyboard | Interactive pilots | Manual, open |

## Resolved versions

The pilots resolved Swift-Highlight 1.14.0, Swift-LSP 0.5.1, Swift-Diff
0.4.0, Swift-JSON 1.14.0, swift-tools-protocols 0.0.10, Swift-Math-LSP
0.1.1 and Swift-Math-Engine 1.0.1. BlockPilot and MarkdownPilot pin
Swift-Markdown-Engine by revision. CI prints each graph before it runs.
