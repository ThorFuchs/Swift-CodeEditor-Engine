// SPDX-License-Identifier: Apache-2.0
#if UI && os(macOS)
import AppKit
import CodeEditorSession
import CodeEditorUI
import Observation
import SwiftHighlightEditor
import SwiftUI
import Testing

/// Accepts every edit and answers nothing. Requests need a ready session.
@MainActor
private final class SilentService: DocumentService {
    var edits = 0
    func open(_ source: SourceSnapshot) async throws {}
    func enqueue(_ edit: SourceEdit) { edits += 1 }
    func close() async throws {}
}

@available(macOS 27, *)
@MainActor @Observable
private final class Pane {
    var text: String
    var selection: TextSelection?
    var writes = 0
    var session: EditorSession

    init(_ text: String, uri: String = "file:///selection.swift") {
        self.text = text
        session = EditorSession(uri: uri, text: text)
    }

    /// The selection as a UTF-16 range of the current text.
    var range: NSRange? {
        guard let selection, case .selection(let range) = selection.indices,
              range.lowerBound >= text.startIndex, range.upperBound <= text.endIndex,
              range.lowerBound.samePosition(in: text.utf16) != nil,
              range.upperBound.samePosition(in: text.utf16) != nil else { return nil }
        return NSRange(range, in: text)
    }

    func select(_ range: NSRange) {
        let bounds = Range(range, in: text)!
        selection = TextSelection(range: bounds)
    }
}

@available(macOS 27, *)
private struct PaneView: View {
    @Bindable var pane: Pane

    var body: some View {
        let text = Binding(get: { pane.text }, set: { pane.text = $0; pane.writes += 1 })
        SessionEditor(text: text, selection: $pane.selection, language: "swift", session: pane.session)
            .id(pane.session.source.opening)
    }
}

@available(macOS 27, *)
private struct Panes: View {
    let panes: [Pane]
    var body: some View {
        HStack(spacing: 0) {
            ForEach(panes.indices, id: \.self) { PaneView(pane: panes[$0]) }
        }
    }
}

@Suite(.serialized)
@MainActor
struct SelectionTests {
    // A non-BMP emoji and a combining sequence precede two equal words.
    private static let text = "😀 e\u{301} key = key\n"
    private static let second = NSRange(location: 12, length: 3)

    @available(macOS 27, *)
    private func editors(in view: NSView) -> [CodeTextView] {
        if let editor = view as? CodeTextView { return [editor] }
        return view.subviews.flatMap { editors(in: $0) }
    }

    @available(macOS 27, *)
    private func host(_ panes: [Pane]) throws -> (NSWindow, NSHostingView<Panes>, [CodeTextView]) {
        let view = NSHostingView(rootView: Panes(panes: panes))
        view.frame = NSRect(x: 0, y: 0, width: 360 * CGFloat(panes.count), height: 240)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let found = editors(in: view)
        try #require(found.count == panes.count)
        return (window, view, found.sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX })
    }

    private func settle(_ view: NSView, until condition: @MainActor () -> Bool = { true }) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(16))
            view.layoutSubtreeIfNeeded()
            if condition() { return }
        } while ContinuousClock.now < deadline
        struct Timeout: Error {}
        throw Timeout()
    }

    @Test func selectionFollowsBothDirectionsAcrossEditUndoAndRedo() async throws {
        guard #available(macOS 27, *) else {
            Issue.record("Run this integration test on macOS 27 or later")
            return
        }
        #expect((Self.text as NSString).substring(with: Self.second) == "key")
        let pane = Pane(Self.text)
        let session = pane.session
        let service = SilentService()
        try await session.start(service)
        let (window, view, found) = try host([pane])
        defer { window.close() }
        let editor = try #require(found.first)
        #expect(window.makeFirstResponder(editor))
        let undo = try #require(editor.undoManager)
        undo.removeAllActions()
        // Let the editor publish its initial caret before any request starts.
        try await settle(view)

        // Host to view: reveal the second occurrence. No edit, no undo step,
        // and a pending hover for the old cursor is obsolete.
        let hover = try #require(session.begin(.hover, at: 0))
        pane.select(Self.second)
        try await settle(view) { editor.selectedRange() == Self.second }
        #expect(session.source.revision == 0)
        #expect(!undo.canUndo)
        #expect(!session.accepts(hover))
        #expect(service.edits == 0)

        // View to host: a cursor move publishes indices into the same text.
        let completion = try #require(session.begin(.completion, at: 12))
        editor.setSelectedRange(NSRange(location: 3, length: 0))
        try await settle(view) { pane.range == NSRange(location: 3, length: 0) }
        #expect(session.source.revision == 0)
        #expect(pane.writes == 0)
        #expect(!undo.canUndo)
        #expect(!session.accepts(completion))

        // Replace the second "key". Both native notifications produce one
        // revision. A request for the new text survives the selection the
        // editor publishes after the edit.
        editor.setSelectedRange(Self.second)
        editor.insertText("value", replacementRange: Self.second)
        #expect(session.source.revision == 1)
        #expect(pane.text == "😀 e\u{301} key = value\n")
        #expect(session.source.text == pane.text)
        #expect(pane.writes == 1)
        let afterEdit = try #require(session.begin(.completion, at: 17))
        try await settle(view) { pane.range == NSRange(location: 17, length: 0) }
        #expect(session.accepts(afterEdit))
        #expect(service.edits == 1)

        editor.breakUndoCoalescing()
        try #require(undo.canUndo)
        undo.undo()
        #expect(pane.text == Self.text)
        #expect(session.source.revision == 2)
        try await settle(view) { pane.range.map { Range($0, in: pane.text) != nil } == true }
        try #require(undo.canRedo)
        undo.redo()
        #expect(pane.text == "😀 e\u{301} key = value\n")
        #expect(session.source.revision == 3)
        #expect(pane.writes == 3)
        #expect(service.edits == 3)

        // Reveal again with indices valid for the current text.
        try await settle(view) { pane.range.map { Range($0, in: pane.text) != nil } == true }
        pane.select(NSRange(location: 12, length: 5))
        try await settle(view) { editor.selectedRange() == NSRange(location: 12, length: 5) }
        #expect(session.source.revision == 3)
        try await session.close()
    }

    @Test func twoViewsKeepIndependentSelections() async throws {
        guard #available(macOS 27, *) else {
            Issue.record("Run this integration test on macOS 27 or later")
            return
        }
        let left = Pane(Self.text, uri: "file:///left.swift")
        let right = Pane(Self.text, uri: "file:///right.swift")
        try await left.session.start(SilentService())
        try await right.session.start(SilentService())
        let (window, view, found) = try host([left, right])
        defer { window.close() }
        try await settle(view)
        let rightBefore = right.selection
        let rightRequest = try #require(right.session.begin(.hover, at: 0))
        left.select(Self.second)
        try await settle(view) { found[0].selectedRange() == Self.second }
        #expect(found[1].selectedRange() != Self.second)
        #expect(right.selection == rightBefore)
        #expect(right.session.accepts(rightRequest))

        found[1].setSelectedRange(NSRange(location: 6, length: 3))
        try await settle(view) { right.range == NSRange(location: 6, length: 3) }
        #expect(left.range == Self.second)
        #expect(found[0].selectedRange() == Self.second)
        #expect(left.session.source.revision == 0)
        #expect(right.session.source.revision == 0)
    }

    @Test func markedTextReopeningAndAMissingServiceKeepEditing() async throws {
        guard #available(macOS 27, *) else {
            Issue.record("Run this integration test on macOS 27 or later")
            return
        }
        // No language service: editing and selection keep working.
        let pane = Pane("let a = 1\n")
        let first = pane.session
        let (window, view, found) = try host([pane])
        defer { window.close() }
        let editor = try #require(found.first)
        #expect(window.makeFirstResponder(editor))
        editor.setSelectedRange(NSRange(location: 4, length: 1))
        editor.setMarkedText("ka", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: 4, length: 1))
        try #require(editor.hasMarkedText())
        editor.insertText("か", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!editor.hasMarkedText())
        #expect(pane.text == "let か = 1\n")
        #expect(first.source.text == pane.text)
        try await settle(view) { pane.range == NSRange(location: 5, length: 0) }

        // Lose focus and come back. The selection is unchanged.
        #expect(window.makeFirstResponder(nil))
        #expect(window.makeFirstResponder(editor))
        #expect(editor.selectedRange() == NSRange(location: 5, length: 0))

        // Close and reopen the same URI. The host keys the view by opening.
        // A late callback for the earlier opening must not reach the new one.
        let revision = first.source.revision
        try await first.close()
        pane.session = EditorSession(uri: first.source.uri, text: pane.text)
        let second = pane.session
        try await settle(view) {
            let current = editors(in: view)
            return current.count == 1 && current[0] !== editor
        }
        #expect(throws: EditorSession.Failure.closed) { try first.replace(with: "late") }
        #expect(first.source.revision == revision)
        let next = try #require(editors(in: view).first)
        #expect(window.makeFirstResponder(next))
        next.insertText("!", replacementRange: NSRange(location: 0, length: 0))
        #expect(second.source.revision == 1)
        #expect(second.source.text == "!let か = 1\n")
        #expect(pane.text == second.source.text)
        #expect(first.source.revision == revision)
        try await second.close()
    }

    @Test func keyboardNavigationAndAccessibilityExposeTheSameState() async throws {
        guard #available(macOS 27, *) else {
            Issue.record("Run this integration test on macOS 27 or later")
            return
        }
        let pane = Pane(Self.text)
        try await pane.session.start(SilentService())
        let (window, view, found) = try host([pane])
        defer { window.close() }
        let editor = try #require(found.first)
        #expect(window.makeFirstResponder(editor))
        #expect(editor.accessibilityRole() == .textArea)
        #expect(editor.accessibilityValue() as? String == pane.text)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        try await settle(view) { pane.range == NSRange(location: 0, length: 0) }

        // Arrow keys step over the emoji's surrogate pair and the combining
        // sequence as single characters.
        editor.moveRight(nil)
        editor.moveRight(nil)
        editor.moveRight(nil)
        try await settle(view) { pane.range == NSRange(location: 5, length: 0) }
        #expect(editor.accessibilitySelectedTextRange() == NSRange(location: 5, length: 0))
        editor.moveToEndOfLine(nil)
        try await settle(view) { pane.range == NSRange(location: 15, length: 0) }
        editor.moveWordLeftAndModifySelection(nil)
        try await settle(view) { pane.range == NSRange(location: 12, length: 3) }
        #expect(editor.accessibilitySelectedText() == "key")
        #expect(pane.session.source.revision == 0)

        // Focus leaves and returns without touching text or selection.
        #expect(window.makeFirstResponder(nil))
        #expect(window.firstResponder !== editor)
        #expect(window.makeFirstResponder(editor))
        #expect(editor.selectedRange() == NSRange(location: 12, length: 3))
        #expect(pane.session.source.revision == 0)
        try await pane.session.close()
    }
}
#endif
