// SPDX-License-Identifier: Apache-2.0
#if LSP
@testable import CodeEditorLSP
import CodeEditorSession
import Foundation
import LanguageServerProtocol
import SwiftHighlight
import SwiftLSP
import Testing

/// Counts what reaches the language service, as a ready binding would.
@MainActor
private final class CountingService: DocumentService {
    var edits = 0
    func open(_ source: SourceSnapshot) async throws {}
    func enqueue(_ edit: SourceEdit) { edits += 1 }
    func close() async throws {}
}

/// A host menu row. Server rows keep their entry; local words keep their own
/// origin. Neither is identified by label or row number.
private enum Row: Hashable {
    case server(CompletionOffer.Entry)
    case local(String)

    var label: String {
        switch self {
        case .server(let entry): entry.candidate.label
        case .local(let word): word
        }
    }
}

/// The host applies an acceptance the way a native view would: only if the
/// range still holds the expected characters, as one reported edit.
@MainActor
@discardableResult
private func apply(_ acceptance: CompletionOffer.Acceptance, to session: EditorSession) throws -> Bool {
    let current = session.source.text as NSString
    guard acceptance.isCurrent(in: session), NSMaxRange(acceptance.range) <= current.length,
          current.substring(with: acceptance.range) == acceptance.expectedText else { return false }
    let next = current.replacingCharacters(in: acceptance.range, with: acceptance.replacement)
    try session.replace(with: next, editedRange: NSRange(location: acceptance.range.location,
                                                         length: acceptance.replacement.utf16.count))
    return true
}

@MainActor
struct CompletionIdentityTests {
    private func offer(_ session: EditorSession, view: EditorView? = nil, at offset: Int,
                       _ candidates: [CodeCompletion]) throws -> CompletionOffer {
        let request = try #require(view?.begin(.completion, at: offset) ?? session.begin(.completion, at: offset))
        return CompletionOffer(candidates: candidates, request: request)
    }

    @Test func aFilteredAndMergedMenuAppliesTheOriginalCandidateOnce() async throws {
        let session = EditorSession(uri: "file:///menu.swift", text: "pr!")
        let service = CountingService()
        try await session.start(service)
        let range = NSRange(location: 0, length: 2)
        let first = CodeCompletion(label: "print", range: range, insertText: "print(a)")
        let second = CodeCompletion(label: "print", range: range, insertText: "print(${1:b})$0", isSnippet: true)
        let offer = try offer(session, at: 2, [first, second])

        // Merge a local word, rank, then filter: server index 1 shows as row 0.
        var rows = offer.entries.map(Row.server) + [.local("printer")]
        rows.reverse()
        rows.removeAll { $0 == .local("printer") }
        guard case .server(let visible) = rows[0] else { Issue.record("Row 0 is local"); return }
        #expect(visible.id.index == 1)
        #expect(rows.map(\.label) == ["print", "print"])

        // Keyboard Return and a click both resolve to the row's entry.
        let accepted = try #require(offer.accept(visible, in: session))
        #expect(accepted.replacement == "print(b)")
        #expect(accepted.expectedText == "pr")
        #expect(accepted.stops == [NSRange(location: 6, length: 1), NSRange(location: 8, length: 0)])
        #expect(try apply(accepted, to: session))
        #expect(session.source.text == "print(b)!")
        #expect(session.source.revision == 1)
        #expect(service.edits == 1)

        // A repeated click, the other row or index 0 cannot apply again.
        #expect(offer.accept(visible, in: session) == nil)
        if case .server(let other) = rows[1] { #expect(offer.accept(other, in: session) == nil) }
        #expect(offer.accept(at: 0, in: session) == nil)
        #expect(session.source.revision == 1)
        try await session.close()
    }

    @Test func entriesOfAnotherOfferOrAlteredEntriesAreRejected() async throws {
        let session = EditorSession(uri: "file:///menu.swift", text: "pr!")
        try await session.start(CountingService())
        let item = CodeCompletion(label: "print", range: NSRange(location: 0, length: 2))
        let older = try offer(session, at: 2, [item])
        let newer = try offer(session, at: 2, [item, item])
        // The older offer was superseded, and its entries never match the newer one.
        #expect(older.accept(older.entries[0], in: session) == nil)
        #expect(newer.accept(older.entries[0], in: session) == nil)
        let forged = CompletionOffer.Entry(id: newer.entries[1].id,
                                           candidate: CodeCompletion(label: "print", range: NSRange(location: 0, length: 3)))
        #expect(newer.accept(forged, in: session) == nil)
        #expect(newer.accept(newer.entries[1], in: session) != nil)
        try await session.close()
    }

    @Test func staleOffersCannotSurviveCursorFocusRestartUndoOrReopen() async throws {
        let item = CodeCompletion(label: "print", range: NSRange(location: 0, length: 2))
        let session = EditorSession(uri: "file:///stale.swift", text: "pr!")
        try await session.start(CountingService())
        let a = session.makeView()
        let b = session.makeView()

        // Cursor movement in the asking view.
        var pending = try offer(session, view: a, at: 2, [item])
        a.selectionChanged()
        #expect(pending.accept(pending.entries[0], in: session) == nil)

        // Focus A -> B -> A cannot revive A's menu.
        pending = try offer(session, view: a, at: 2, [item])
        a.focusChanged()
        b.focusChanged()
        a.focusChanged()
        #expect(!pending.isCurrent(in: session))
        #expect(pending.accept(pending.entries[0], in: session) == nil)

        // Detaching inactive B keeps A's request. B's own request ends.
        pending = try offer(session, view: a, at: 2, [item])
        let inactive = try offer(session, view: b, at: 2, [item])
        b.detach()
        #expect(!b.isAttached)
        #expect(b.begin(.completion, at: 2) == nil)
        #expect(inactive.accept(inactive.entries[0], in: session) == nil)
        #expect(pending.isCurrent(in: session))

        // A newer, empty response supersedes the menu.
        let empty = try offer(session, view: a, at: 2, [])
        #expect(empty.entries.isEmpty)
        #expect(pending.accept(pending.entries[0], in: session) == nil)

        // Service restart.
        pending = try offer(session, view: a, at: 2, [item])
        try await session.stop()
        try await session.start(CountingService())
        #expect(pending.accept(pending.entries[0], in: session) == nil)

        // Edit then Undo restores the bytes, not the request.
        pending = try offer(session, view: a, at: 2, [item])
        try session.replace(with: "p!", editedRange: NSRange(location: 1, length: 0))
        try session.replace(with: "pr!", editedRange: NSRange(location: 1, length: 1))
        #expect(session.source.text == "pr!")
        #expect(pending.accept(pending.entries[0], in: session) == nil)

        // Close and reopen the same URI with the same text.
        pending = try offer(session, view: a, at: 2, [item])
        try await session.close()
        #expect(!a.isAttached)
        let reopened = EditorSession(uri: session.source.uri, text: "pr!")
        try await reopened.start(CountingService())
        #expect(pending.accept(pending.entries[0], in: reopened) == nil)
        #expect(reopened.source.text == "pr!")
        // A view of another session cannot ask on this one.
        #expect(reopened.makeView().begin(.completion, at: 2) != nil)
        try await reopened.close()
    }

    @Test func anEqualWordThatMovedIsNotReplaced() async throws {
        let session = EditorSession(uri: "file:///moved.swift", text: "pr pr")
        let service = CountingService()
        try await session.start(service)
        let menu = try offer(session, at: 5, [CodeCompletion(label: "print", range: NSRange(location: 3, length: 2))])
        let accepted = try #require(menu.accept(menu.entries[0], in: session))
        // Typing lands before the native view applies the acceptance. The
        // range still holds "pr", but it is now the second word, not the third.
        try session.replace(with: "pr pr pr", editedRange: NSRange(location: 0, length: 3))
        #expect((session.source.text as NSString).substring(with: accepted.range) == accepted.expectedText)
        #expect(!accepted.isCurrent(in: session))
        #expect(try !apply(accepted, to: session))
        #expect(session.source.text == "pr pr pr" && service.edits == 1)
        try await session.close()
    }

    @Test func unicodeRangesSnippetsUndoAndVeto() async throws {
        // A surrogate pair and a combining sequence before the word.
        let text = "😀e\u{301} pr!"
        let session = EditorSession(uri: "file:///unicode.swift", text: text)
        let service = CountingService()
        try await session.start(service)
        let caret = 7
        #expect((text as NSString).substring(with: NSRange(location: 5, length: 2)) == "pr")
        let valid = CodeCompletion(label: "print", range: NSRange(location: 5, length: 2),
                                   insertText: "print(${1:x}, ${2:y})$0", isSnippet: true)
        for broken in [NSRange(location: 1, length: 5), NSRange(location: 5, length: 9),
                       NSRange(location: -1, length: 2)] {
            let rejected = try offer(session, at: caret, [CodeCompletion(label: "print", range: broken)])
            #expect(rejected.accept(rejected.entries[0], in: session) == nil)
        }
        let menu = try offer(session, at: caret, [valid])
        let accepted = try #require(menu.accept(menu.entries[0], in: session))
        #expect(accepted.replacement == "print(x, y)")
        #expect(accepted.stops == [NSRange(location: 11, length: 1), NSRange(location: 14, length: 1), NSRange(location: 16, length: 0)])

        // A native veto: the range no longer holds the expected text.
        let vetoed = CompletionOffer.Acceptance(range: accepted.range, replacement: accepted.replacement,
                                                stops: accepted.stops, expectedText: "pX",
                                                source: session.source)
        #expect(try !apply(vetoed, to: session))
        #expect(session.source.revision == 0 && service.edits == 0)

        // Accept, Undo and Redo: one revision and one service edit each.
        #expect(try apply(accepted, to: session))
        #expect(session.source.text == "😀e\u{301} print(x, y)!")
        #expect(session.source.revision == 1 && service.edits == 1)
        try session.replace(with: text, editedRange: NSRange(location: 5, length: 2))
        #expect(session.source.revision == 2 && service.edits == 2)
        try session.replace(with: "😀e\u{301} print(x, y)!", editedRange: NSRange(location: 5, length: 11))
        #expect(session.source.revision == 3 && service.edits == 3)
        try await session.close()
    }
}

/// Real Swift-LSP transport with a controllable echo server.
@MainActor
struct DelayedCompletionTests {
    @Test func aStaleReplyLeavesTheSuffixIntactAndAFreshRequestWorks() async throws {
        let handler = EchoServer()
        let (clientEnd, serverEnd) = InMemoryTransport.pair()
        let server = LanguageClientConnection(transport: serverEnd, handler: handler)
        let run = Task { try await server.run() }
        let client = LanguageServerConnection(transport: clientEnd)
        try await client.start()
        let diagnostics = DiagnosticsStore()
        await diagnostics.observe(client)
        let result = try await client.initialize(InitializeRequest(
            rootURI: nil, capabilities: .swiftLSP, workspaceFolders: nil
        ))
        var registry = LanguageServiceRegistry()
        registry.setProvider(LanguageServiceProvider(name: "Echo", sharing: client,
                                                     capabilities: result.capabilities, diagnostics: diagnostics),
                             for: .swift, in: .document)
        let route = try #require(registry.resolve(.fileExtension("swift")))
        let session = EditorSession(uri: "file:///delay.swift", text: "pr!")
        let view = session.makeView()
        try await route.withBinding(to: session) { binding in
            // 1. The reply arrives after Backspace removed "r".
            handler.holdCompletion.withLock { $0 = "pr!" }
            let delayed = Task { await binding.completionOffer(at: 2, trigger: .invoked, in: view) }
            for await _ in handler.receivedCompletion.stream { break }
            try session.replace(with: "p!", editedRange: NSRange(location: 1, length: 0))
            handler.releaseCompletion.continuation.yield()
            #expect(await delayed.value == nil)
            #expect(session.source.text == "p!")

            // 2. The menu is already visible when Backspace happens.
            try session.replace(with: "pr!", editedRange: NSRange(location: 1, length: 1))
            let visible = try #require(await binding.completionOffer(at: 2, trigger: .invoked, in: view))
            let row = try #require(visible.entries.first { $0.candidate.label == "print" })
            #expect(row.candidate.range == NSRange(location: 0, length: 2))
            try session.replace(with: "p!", editedRange: NSRange(location: 1, length: 0))
            #expect(visible.accept(row, in: session) == nil)
            #expect(session.source.text == "p!")
            #expect(session.source.revision == 3)

            // 3. A fresh request on a valid continuation replaces the word only.
            try session.replace(with: "pri!", editedRange: NSRange(location: 1, length: 2))
            let fresh = try #require(await binding.completionOffer(at: 3, trigger: .invoked, in: view))
            let print = try #require(fresh.entries.first { $0.candidate.label == "print" })
            let accepted = try #require(fresh.accept(print, in: session))
            #expect(accepted.range == NSRange(location: 0, length: 3) && accepted.expectedText == "pri")
            #expect(try apply(accepted, to: session))
            #expect(session.source.text == "print!")
            #expect(await binding.hover(at: 0, in: view)?.markdown == "print!")
        }
        try await session.close()
        try await client.shutdown()
        _ = try await run.value
    }
}
#endif
