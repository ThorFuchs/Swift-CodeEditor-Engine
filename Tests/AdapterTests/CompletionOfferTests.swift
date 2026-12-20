// SPDX-License-Identifier: Apache-2.0
#if LSP
@testable import CodeEditorLSP
import CodeEditorSession
import Foundation
import SwiftHighlight
import Testing

@MainActor
private final class IdleService: DocumentService {
    func open(_ source: SourceSnapshot) async throws {}
    func enqueue(_ edit: SourceEdit) {}
    func close() async throws {}
}

@MainActor
struct CompletionOfferTests {
    private func offer(in session: EditorSession) throws -> CompletionOffer {
        let request = try #require(session.begin(.completion, at: 2))
        let candidate = CodeCompletion(label: "foo", range: NSRange(location: 0, length: 2),
                                       insertText: "foo($1)$0", isSnippet: true)
        return CompletionOffer(candidates: [candidate], request: request)
    }

    @Test func acceptanceIsSingleUseAndPreservesSnippetStops() async throws {
        let editor = EditorSession(uri: "file:///test", text: "fo")
        try await editor.start(IdleService())
        let suggestion = try offer(in: editor)
        #expect(suggestion.accept(at: -1, in: editor) == nil)
        #expect(suggestion.accept(at: 1, in: editor) == nil)
        let accepted = try #require(suggestion.accept(at: 0, in: editor))
        #expect(accepted.range == NSRange(location: 0, length: 2))
        #expect(accepted.replacement == "foo()")
        #expect(accepted.stops.first?.location == 4)
        #expect(suggestion.accept(at: 0, in: editor) == nil)
        #expect(editor.source.text == "fo")
        try await editor.close()
    }

    @Test func aMenuCannotOutliveItsRequest() async throws {
        let editor = EditorSession(uri: "file:///test", text: "fo")
        let other = EditorSession(uri: editor.source.uri, text: "fo")
        try await editor.start(IdleService())
        try await other.start(IdleService())
        let first = try offer(in: editor)
        #expect(first.accept(at: 0, in: other) == nil)
        let second = try offer(in: editor)
        #expect(first.accept(at: 0, in: editor) == nil)
        editor.invalidateRequests()
        #expect(second.accept(at: 0, in: editor) == nil)
        let third = try offer(in: editor)
        try editor.replace(with: "foo")
        try editor.replace(with: "fo")
        #expect(third.accept(at: 0, in: editor) == nil)
        let fourth = try offer(in: editor)
        try await editor.stop()
        try await editor.start(IdleService())
        #expect(fourth.accept(at: 0, in: editor) == nil)
        try await editor.close()
        try await other.close()
    }

    @Test func malformedCandidateIsRejectedBeforeExpansion() async throws {
        let editor = EditorSession(uri: "file:///test", text: "😀")
        try await editor.start(IdleService())
        let request = try #require(editor.begin(.completion, at: 2))
        for span in [NSRange(location: 1, length: 1), NSRange(location: NSNotFound, length: 2),
                     NSRange(location: 0, length: Int.max)] {
            let item = CodeCompletion(label: "hello", range: span)
            let suggestion = CompletionOffer(candidates: [item], request: request)
            #expect(suggestion.accept(at: 0, in: editor) == nil)
        }
        try await editor.close()
    }
}
#endif
