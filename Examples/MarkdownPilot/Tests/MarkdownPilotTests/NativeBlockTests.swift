// SPDX-License-Identifier: Apache-2.0
#if os(macOS)
import AppKit
import CodeEditorSession
import CodeEditorUI
import MarkdownSemantics
import MarkdownSession
import SwiftHighlightEditor
import SwiftUI
import SwiftUIMDEditor
import Testing
@testable import MarkdownPilot

@Suite(.serialized)
@MainActor
struct NativeBlockTests {
    private func host<V: View>(_ root: V) -> (NSWindow, NSHostingView<V>) {
        let view = NSHostingView(rootView: root)
        view.frame = NSRect(x: 0, y: 0, width: 720, height: 560)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        return (window, view)
    }

    @available(macOS 27, *)
    private func editors(in view: NSView) -> [CodeTextView] {
        if let editor = view as? CodeTextView { return [editor] }
        return view.subviews.flatMap { editors(in: $0) }
    }

    // A SwiftUI render pass may follow the actor acknowledgement. Observe
    // the same hosted tree until it reflects that change, without remounting.
    @available(macOS 27, *)
    private func waitForEditors(_ count: Int, in view: NSView) async throws -> [CodeTextView] {
        let deadline = ContinuousClock.now + .seconds(3)
        while true {
            view.layoutSubtreeIfNeeded()
            let visible = editors(in: view)
            if visible.count == count || ContinuousClock.now >= deadline { return visible }
            try await Task.sleep(for: .milliseconds(16))
        }
    }

    @Test func editOneParagraphThroughTextKitAndReturnToRenderedBlocks() async throws {
        guard #available(macOS 27, *) else {
            Issue.record("Run on macOS 27 or later")
            return
        }
        let paragraph = "Orbit 😀 **one**."
        let prefix = "\u{FEFF}# Übung\r\n\r\n" + paragraph + "\r\n\r\n"
        let suffix = "\r\n\r\n~~~text\r\none\r\n~~~\r\n"
        let input = prefix + paragraph + suffix
        let document = MarkdownSession()
        try await document.open(SourceText(input))
        let before = try #require(await document.snapshot)
        let paragraphs = before.blocks.filter { $0.kind == .paragraph }
        try #require(paragraphs.count == 2)
        let page = try await BlockWorkspace(document: document)
        try await page.begin(paragraphs[1].id)
        let draft = try #require(page.active)
        let (window, view) = host(BlockPage(workspace: page))
        defer { window.close() }
        let initial = try await waitForEditors(1, in: view)
        let native = try #require(initial.only)
        #expect(native.textLayoutManager != nil)
        #expect(native.string == paragraph)
        #expect(native.language == "markdown")
        #expect(window.makeFirstResponder(native))
        let word = NSRange(location: "Orbit 😀 **".utf16.count, length: 3)
        native.insertText("two", replacementRange: word)
        let edited = "Orbit 😀 **two**."
        #expect(draft.text == edited)
        #expect(draft.editor.source.text == edited)
        #expect(draft.editor.source.revision == 1)
        let stillOriginal = await document.snapshot
        #expect(stillOriginal?.source.bytes == Array(input.utf8))
        try await page.apply(page.capture())
        let after = try #require(await document.snapshot)
        #expect(after.source.bytes == Array((prefix + edited + suffix).utf8))
        #expect(after.revision.number == before.revision.number + 1)
        #expect(after.blocks.map(\.id) == before.blocks.map(\.id))
        #expect(page.prepared.revision == after.revision)
        #expect(page.prepared.reusedBlocks == 3)
        #expect(draft.editor.isClosed)
        #expect(page.active == nil)
        let inactive = try await waitForEditors(0, in: view)
        #expect(inactive.isEmpty)

        // Same live window, different row, and a fresh native input stack.
        try await page.begin(paragraphs[0].id)
        let reopened = try await waitForEditors(1, in: view)
        let other = try #require(reopened.only)
        #expect(other !== native)
        #expect(other.string == paragraph)
        let current = try #require(page.active)
        #expect(current.editor.source.revision == 0)
        other.insertText("cancel", replacementRange: word)
        #expect(current.text == "Orbit 😀 **cancel**.")
        try await page.discard()
        #expect(current.editor.isClosed)
        let final = try #require(await document.snapshot)
        #expect(final.source.bytes == after.source.bytes)
        #expect(final.revision == after.revision)
        print("TextKit 2 | one editor | second paragraph updated | 3 native blocks reused | discard preserved bytes")
    }

    @Test func newerTypingSurvivesAcknowledgementInSameTextView() async throws {
        guard #available(macOS 27, *) else {
            Issue.record("Run on macOS 27 or later")
            return
        }
        let document = MarkdownSession()
        try await document.open(SourceText("Orbit.\n"))
        let before = try #require(await document.snapshot)
        let block = try #require(before.blocks.first)
        let page = try await BlockWorkspace(document: document)
        try await page.begin(block.id)
        let (window, view) = host(BlockPage(workspace: page))
        defer { window.close() }
        let initial = try await waitForEditors(1, in: view)
        let editor = try #require(initial.only)
        editor.insertText("s", replacementRange: NSRange(location: 5, length: 0))
        let first = try page.capture()
        editor.insertText("!", replacementRange: NSRange(location: 6, length: 1))
        let caret = editor.selectedRange()
        try await page.apply(first)
        let accepted = await document.source(of: block.id)
        #expect(accepted == "Orbits.")
        let draft = try #require(page.active)
        #expect(draft.text == "Orbits!")
        #expect(draft.editor.source.revision == 2)
        view.layoutSubtreeIfNeeded()
        #expect(editors(in: view).only === editor)
        #expect(editor.selectedRange() == caret)
        #expect(editor.string == "Orbits!")
        try await page.apply(page.capture())
        let final = await document.source(of: block.id)
        #expect(final == "Orbits!")
        #expect(page.prepared.revision.number == 3)
    }

    // Exercise the existing SwiftUIMDEditor slot independently. Its current
    // model has its own commit path. Never send that commit to a second writer.
    @Test func upstreamEditorSlotReceivesNativeUndoAndCommit() async throws {
        guard #available(macOS 27, *) else {
            Issue.record("Run on macOS 27 or later")
            return
        }
        let document = MarkdownSession()
        try await document.open(SourceText("# Heading\n\nFirst.\n\nLast.\n"))
        let prepared = try #require(try await document.nativePreparation())
        let model = MarkdownBlockEditorModel(document: prepared.document)
        try #require(model.rows.count == 3)
        await model.activate(model.rows[1].id)
        let session = EditorSession(uri: "file:///slot.md", text: model.draft)
        let root = MarkdownBlockEditor(model, editor: { (input: MarkdownBlockEditorInput) in
            SessionEditor(text: input.text, language: "markdown", session: session).frame(height: 110)
        })
        let (window, view) = host(root)
        defer { window.close() }
        let initial = try await waitForEditors(1, in: view)
        let native = try #require(initial.only)
        #expect(native.textLayoutManager != nil)
        #expect(window.makeFirstResponder(native))
        #expect(native.string == "First.")
        let word = NSRange(location: 0, length: 5)
        native.insertText("Second", replacementRange: word)
        #expect(model.draft == "Second.")
        #expect(session.source.revision == 1)
        native.breakUndoCoalescing()
        let undo = try #require(native.undoManager)
        try #require(undo.canUndo)
        undo.undo()
        #expect(native.string == "First.")
        #expect(model.draft == "First.")
        #expect(session.source.text == "First.")
        #expect(session.source.revision == 2)
        try #require(undo.canRedo)
        undo.redo()
        #expect(native.string == "Second.")
        #expect(model.draft == "Second.")
        #expect(session.source.text == "Second.")
        #expect(session.source.revision == 3)
        native.insertText("Revised", replacementRange: NSRange(location: 0, length: 6))
        #expect(session.source.revision == 4)
        await model.commit()
        #expect(model.lastError == nil)
        #expect(model.document.source == "# Heading\n\nRevised.\n\nLast.\n")
        try await session.close()
        print("MarkdownBlockEditor | native edit, undo, redo and re-edit | one committed paragraph")
    }
}

private extension Array {
    var only: Element? { count == 1 ? first : nil }
}
#endif
