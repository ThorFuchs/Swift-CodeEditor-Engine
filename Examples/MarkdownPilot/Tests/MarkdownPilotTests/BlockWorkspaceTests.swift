// SPDX-License-Identifier: Apache-2.0
import MarkdownSemantics
import MarkdownSession
import Testing
@testable import MarkdownPilot

@MainActor
struct BlockWorkspaceTests {
    private func open() async throws -> (BlockWorkspace, BlockID, BlockID) {
        let document = MarkdownSession()
        try await document.open(SourceText("# Heading\n\nA paragraph.\n\nA paragraph.\n"))
        let snapshot = try #require(await document.snapshot)
        let page = try await BlockWorkspace(document: document)
        let ids = snapshot.blocks.filter { $0.kind == .paragraph }.map(\.id)
        try #require(ids.count == 2)
        try await page.begin(ids[1])
        return (page, ids[0], ids[1])
    }

    @Test func staleRevisionKeepsDraftAndNewerDocument() async throws {
        let (page, _, _) = try await open()
        let draft = try #require(page.active)
        draft.text = "Local version"
        try draft.editor.replace(with: draft.text)
        let edit = try page.capture()
        try await page.document.apply(.init(base: page.prepared.revision, range: 0..<0, replacement: "Intro\n\n"))
        let moved = try #require(await page.document.snapshot)
        do {
            try await page.apply(edit)
            Issue.record("A moved paragraph accepted a stale write")
        } catch BlockFailure.staleBlock {}
        #expect(page.active === draft)
        #expect(draft.text == "Local version")
        let current = await page.document.snapshot
        #expect(current?.source.bytes == moved.source.bytes)
        try await page.discard()
        #expect(page.prepared.revision == moved.revision)
        #expect(draft.editor.isClosed)
    }

    @Test func changedFocusRejectsEditEvenAtSameRevision() async throws {
        let (page, first, _) = try await open()
        let draft = try #require(page.active)
        draft.text = "Wrong destination"
        try draft.editor.replace(with: draft.text)
        let edit = try page.capture()
        await page.document.activate(first)
        do {
            try await page.apply(edit)
            Issue.record("The document actor accepted the wrong active block")
        } catch BlockFailure.staleBlock {}
        try await page.discard()
        let selected = await page.document.activeBlock
        #expect(selected == first)
        #expect(page.prepared.revision.number == 1)
    }

    @Test func unchangedDraftAndReopeningDoNotWrite() async throws {
        let (page, _, second) = try await open()
        let old = try page.capture()
        try await page.apply(old)
        try await page.begin(second)
        do {
            try await page.apply(old)
            Issue.record("A prior opening saved into a new one")
        } catch BlockFailure.staleBlock {}
        #expect(page.prepared.revision.number == 1)
        let draft = try #require(page.active)
        draft.text = "Binding arrived first"
        #expect(throws: BlockFailure.incompleteEdit) { try page.capture() }
        try await page.discard()
    }
}
