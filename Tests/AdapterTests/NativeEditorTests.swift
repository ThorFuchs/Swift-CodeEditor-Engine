// SPDX-License-Identifier: Apache-2.0
#if UI && os(macOS)
import AppKit
import CodeEditorSession
import CodeEditorUI
import SwiftHighlightEditor
import SwiftUI
import Testing

@MainActor
struct NativeEditorTests {
    @MainActor private final class Buffer {
        var writes = 0
        var text = "let a = 1" { didSet { writes += 1 } }
    }

    @available(macOS 27, *)
    private func findEditor(in view: NSView) -> CodeTextView? {
        if let editor = view as? CodeTextView { return editor }
        for child in view.subviews {
            if let editor = findEditor(in: child) { return editor }
        }
        return nil
    }

    @Test func textKitEditReachesHostAndSessionOnce() throws {
        guard #available(macOS 27, *) else {
            Issue.record("Run this integration test on macOS 27 or later")
            return
        }
        let buffer = Buffer()
        let binding = Binding(get: { buffer.text }, set: { buffer.text = $0 })
        let session = EditorSession(uri: "file:///sample.swift", text: buffer.text)
        let view = SessionEditor(text: binding, language: "swift", session: session)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 460, height: 240)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let editor = try #require(findEditor(in: host))
        #expect(editor.textLayoutManager != nil)
        #expect(editor.string == buffer.text)
        #expect(window.makeFirstResponder(editor))
        editor.insertText("2", replacementRange: NSRange(location: 8, length: 1))
        #expect(buffer.text == "let a = 2")
        #expect(session.source.text == buffer.text)
        #expect(session.source.revision == 1)
        #expect(buffer.writes == 1)
        // The text view returns a bridged string. Neither the session nor
        // the host may keep it, since reading its UTF-8 is slow.
        #expect(session.source.text.isContiguousUTF8)
        #expect(buffer.text.isContiguousUTF8)
        editor.breakUndoCoalescing()
        let undo = try #require(editor.undoManager)
        try #require(undo.canUndo)
        undo.undo()
        #expect(buffer.text == "let a = 1")
        #expect(session.source.text == buffer.text)
        #expect(session.source.revision == 2)
        #expect(buffer.writes == 2)
        try #require(undo.canRedo)
        undo.redo()
        #expect(buffer.text == "let a = 2")
        #expect(session.source.text == buffer.text)
        #expect(session.source.revision == 3)
        #expect(buffer.writes == 3)
    }
}
#endif
