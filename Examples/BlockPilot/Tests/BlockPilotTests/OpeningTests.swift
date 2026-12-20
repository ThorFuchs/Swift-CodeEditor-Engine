// SPDX-License-Identifier: Apache-2.0
import MarkdownSemantics
import MarkdownSession
import SwiftUIMDEditorCore
import Testing
@testable import BlockPilot

@MainActor
struct OpeningTests {
    @Test func sameBlockReopenedIgnoresOldBinding() async throws {
        let page = try await BlockDocument(source: "\u{FEFF}# Übung\r\n\r\nSame.\r\n\r\nSame.\r\n")
        let model = page.model
        let rows = model.rows.map(\.id)
        try #require(rows.count == 3)
        await model.activate(rows[1])
        let first = BlockOpening(model: model, request: try #require(model.caretRequest))
        first.text = "Changed.\nSecond line."
        #expect(model.perform(.crossEdge(.bottom, column: 3)))
        first.text = "Late notification"
        #expect(model.activeBlock == rows[2])
        #expect(model.draft == "Same.")
        await model.settle()
        let after = try #require(await page.session.snapshot)
        #expect(after.revision.number == 2)
        let expected = "\u{FEFF}# Übung\r\n\r\nChanged.\r\nSecond line.\r\n\r\nSame.\r\n"
        #expect(after.source.bytes == Array(expected.utf8))
        #expect(model.rows.map(\.id) == rows)
        #expect(model.perform(.crossEdge(.top, column: 3)))
        let current = BlockOpening(model: model, request: try #require(model.caretRequest))
        #expect(current.request.block == first.request.block)
        #expect(current.request.generation != first.request.generation)
        #expect(current.offset == "Changed.\nSec".utf16.count)
        first.text = "Late write after returning"
        #expect(current.text == "Changed.\nSecond line.")
        await model.commit()
        let final = try #require(await page.session.snapshot)
        #expect(final.revision == after.revision)
    }

    @Test func destinationColumnNeverBisectsACharacter() {
        let text = "😀abc\ne\u{301}🌙"
        #expect(BlockOpening.caretOffset(.firstLine(column: 1), in: text) == 0)
        #expect(BlockOpening.caretOffset(.firstLine(column: 2), in: text) == 2)
        #expect(BlockOpening.caretOffset(.firstLine(column: 200), in: text) == 5)
        #expect(BlockOpening.caretOffset(.lastLine(column: 1), in: text) == 6)
        #expect(BlockOpening.caretOffset(.lastLine(column: 3), in: text) == 8)
        #expect(BlockOpening.caretOffset(.end, in: text) == 10)
        #expect(BlockOpening.caretOffset(.start, in: "") == 0)
    }

    @Test func hostEditRefusesOldCommitAndPreservesDraft() async throws {
        let page = try await BlockDocument(source: "Before.\n\nAfter.")
        let model = page.model
        await model.activate(try #require(model.rows.first).id)
        let opening = BlockOpening(model: model, request: try #require(model.caretRequest))
        opening.text = "Local edit."
        let base = try #require(await page.session.snapshot)
        try await page.session.apply(.init(base: base.revision, range: 0..<0, replacement: "Host. "))
        await model.commit()
        guard case .commitFailed(_, let draft, _) = model.lastError else {
            Issue.record("Expected a stale write refusal")
            return
        }
        #expect(draft == "Local edit.")
        let after = try #require(await page.session.snapshot)
        #expect(after.revision.number == 2)
        #expect(after.source.bytes == Array("Host. Before.\n\nAfter.".utf8))
    }
}
