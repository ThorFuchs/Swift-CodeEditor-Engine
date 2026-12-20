// SPDX-License-Identifier: Apache-2.0
import CodeEditorLSP
import CodeEditorSession
import Foundation
import LanguageServerProtocol
import MarkdownSemantics
import MarkdownSession
import SwiftHighlight
import SwiftLSP
import SwiftMathLSP

private enum Failure: Error {
    case missingSource, occurrences, ambiguousSpan, completion, wrongRange
    case duplicateAcceptance, unexpectedDelta, unexpectedBytes, staleWrite
}

/// A document opening and the occurrence selected by the host. OccurrenceID
/// already includes revision, block ID and ordinal within that block.
private struct Anchor: Hashable, Sendable {
    let document: ObjectIdentifier
    let occurrence: OccurrenceID
}

private func formulas(_ snapshot: DocumentSnapshot) throws -> [Occurrence] {
    let items = snapshot.occurrences.filter { $0.kind == .inlineMath }
    guard items.count == 2, items[0].id.block == items[1].id.block,
          items[0].id.ordinal != items[1].id.ordinal else { throw Failure.occurrences }
    return items
}

@main
enum MarkdownPilot {
    @MainActor
    static func main() async throws {
        #if os(macOS)
        if CommandLine.arguments.contains("--editor") {
            guard #available(macOS 27, *) else {
                print("The TextKit pilot requires macOS 27 or later.")
                return
            }
            MarkdownApp.main()
            return
        }
        #endif
        let prefix = "\u{FEFF}# Übung 😀\r\n\r\n"
        let suffix = "\r\n\r\n```text\r\n$α+\\fr$\r\n```\r\n"
        let paragraph = #"First $α+\fr$ and second $α+\fr$."#
        let input = prefix + paragraph + suffix
        let document = MarkdownSession()
        try await document.open(SourceText(input))
        guard let before = await document.snapshot else { throw Failure.missingSource }

        // The Markdown parser chooses the second occurrence. No substring
        // search and no delimiter scan over the document or fenced literal.
        let selected = try formulas(before)[1]
        await document.activate(selected.id.block)
        guard selected.precision == .exact, let span = selected.span, span.count >= 2,
              let original = before.source.originalBytes(in: span),
              original.elementsEqual(("$" + selected.payload + "$").utf8) else {
            throw Failure.ambiguousSpan
        }
        let editor = EditorSession(uri: "file:///selection.katex", text: selected.payload)
        let anchor = Anchor(document: ObjectIdentifier(document), occurrence: selected.id)
        let fragment = try SourceFragment(
            anchor: anchor, bytes: before.source.bytes,
            range: (span.lowerBound + 1)..<(span.upperBound - 1), source: editor.source
        )

        let (client, _) = try await MathLanguageServer.inProcess()
        let store = DiagnosticsStore()
        await store.observe(client)
        let initialized = try await client.initialize(InitializeRequest(
            rootURI: nil, capabilities: .swiftLSP, workspaceFolders: nil
        ))
        let service = try await LanguageBinding.attach(
            to: editor, language: Language(rawValue: "katex"), connection: client,
            capabilities: initialized.capabilities, diagnostics: store
        )
        guard let offer = await service.completionOffer(at: editor.source.text.utf16.count, trigger: .invoked),
              let index = offer.candidates.firstIndex(where: { $0.label == #"\frac"# }),
              let edit = offer.accept(at: index, in: editor),
              edit.range == NSRange(location: 2, length: 3),
              edit.replacement == #"\frac{}{}"# else { throw Failure.completion }
        guard offer.accept(at: index, in: editor) == nil else { throw Failure.duplicateAcceptance }
        guard let live = await document.snapshot else { throw Failure.missingSource }
        let current = Anchor(document: ObjectIdentifier(document), occurrence: try formulas(live)[1].id)
        let bytes = try fragment.originalRange(for: edit.range, in: editor, current: current)
        let expectedStart = (prefix + #"First $α+\fr$ and second $α+"#).utf8.count
        guard bytes == expectedStart..<(expectedStart + 3) else { throw Failure.wrongRange }

        let delta = try await document.apply(.init(
            base: anchor.occurrence.revision, range: bytes, replacement: edit.replacement
        ))
        guard let after = await document.snapshot, delta.changed == [selected.id.block],
              delta.removed.isEmpty, delta.inserted.isEmpty,
              before.blocks.map(\.id) == after.blocks.map(\.id) else { throw Failure.unexpectedDelta }
        let expected = prefix + #"First $α+\fr$ and second $α+\frac{}{}$."# + suffix
        guard after.source.bytes == Array(expected.utf8), before.source.bytes == Array(input.utf8) else {
            throw Failure.unexpectedBytes
        }
        print("r\(before.revision.number) -> r\(after.revision.number) | local UTF-16 2..<5 | host UTF-8 \(bytes)")
        print("changed \(delta.changed.count) block | original BOM, CRLF, first formula and fenced text preserved")

        try await editor.close()

        // Bind the other occurrence separately. Keep the menu open across
        // a host edit that moves the paragraph without changing this formula.
        let unchanged = try formulas(after)[0]
        guard let first = unchanged.span, unchanged.precision == .exact,
              let originalFirst = after.source.originalBytes(in: first),
              originalFirst.elementsEqual(("$" + unchanged.payload + "$").utf8)
        else { throw Failure.occurrences }
        let other = EditorSession(uri: "file:///first.katex", text: unchanged.payload)
        let old = Anchor(document: ObjectIdentifier(document), occurrence: unchanged.id)
        let previous = try SourceFragment(
            anchor: old, bytes: after.source.bytes,
            range: (first.lowerBound + 1)..<(first.upperBound - 1), source: other.source
        )
        let otherService = try await LanguageBinding.attach(
            to: other, language: Language(rawValue: "katex"), connection: client,
            capabilities: initialized.capabilities, diagnostics: store
        )
        guard let menu = await otherService.completionOffer(at: other.source.text.utf16.count, trigger: .invoked),
              let choice = menu.candidates.firstIndex(where: { $0.label == #"\frac"# }) else {
            throw Failure.completion
        }
        let pending = try previous.originalRange(for: menu.candidates[choice].range, in: other, current: old)
        try await document.apply(.init(base: after.revision, range: 3..<3, replacement: "Intro\r\n\r\n"))
        guard let moved = await document.snapshot else { throw Failure.missingSource }
        let updated = Anchor(document: ObjectIdentifier(document), occurrence: try formulas(moved)[0].id)
        guard let late = menu.accept(at: choice, in: other) else { throw Failure.completion }
        do {
            _ = try previous.originalRange(for: late.range, in: other, current: updated)
            throw Failure.staleWrite
        } catch SourceFragment<Anchor>.Failure.staleAnchor {}
        do {
            try await document.apply(.init(base: old.occurrence.revision, range: pending,
                                           replacement: late.replacement))
            throw Failure.staleWrite
        } catch SessionError.staleBase {}
        guard await document.snapshot?.source.bytes == moved.source.bytes else { throw Failure.staleWrite }
        print("late edit rejected by fragment and by MarkdownSession after paragraph moved")
        try await other.close()
        try await client.shutdown()
        try await verifyDraft(in: document, block: updated.occurrence.block)
    }
}
