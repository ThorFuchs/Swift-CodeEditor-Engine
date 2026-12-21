// SPDX-License-Identifier: Apache-2.0
#if UI && LSP && os(macOS)
import AppKit
@testable import CodeEditorLSP
import CodeEditorSession
import CodeEditorUI
import Observation
import SwiftHighlight
import SwiftHighlightEditor
import SwiftUI
import Testing

/// Counts what reaches the language service.
@MainActor
private final class EditCounter: DocumentService {
    var edits = 0
    func open(_ source: SourceSnapshot) async throws {}
    func enqueue(_ edit: SourceEdit) { edits += 1 }
    func close() async throws {}
}

/// One open source shown in several native views, as a host would keep it:
/// one text, one session, one selection and `EditorView` per view.
@available(macOS 27, *)
@MainActor @Observable
private final class SharedSource {
    var text: String
    var writes = 0
    /// Every value the views wrote, to show what an extra write held.
    var history: [String] = []
    let session: EditorSession
    var selections: [TextSelection?]
    let views: [EditorView]
    /// Applied by the first view only.
    var replacement: CodeTextReplacement?

    init(_ text: String, views count: Int) {
        let session = EditorSession(uri: "file:///shared.swift", text: text)
        self.text = text
        self.session = session
        selections = Array(repeating: nil, count: count)
        views = (0..<count).map { _ in session.makeView() }
    }
}

@available(macOS 27, *)
private struct DocumentViews: View {
    @Bindable var document: SharedSource

    var body: some View {
        let text = Binding(get: { document.text }, set: {
            document.text = $0
            document.writes += 1
            document.history.append($0)
        })
        HStack(spacing: 0) {
            ForEach(document.views.indices, id: \.self) { index in
                SessionEditor(text: text, selection: $document.selections[index], language: "swift",
                              session: document.session, view: document.views[index])
                    .codeTextReplacement(index == 0 ? document.replacement : nil)
            }
        }
    }
}

@Suite(.serialized)
@MainActor
struct MultiViewTests {
    @available(macOS 27, *)
    private func editors(in view: NSView) -> [CodeTextView] {
        if let editor = view as? CodeTextView { return [editor] }
        return view.subviews.flatMap { editors(in: $0) }
    }

    @available(macOS 27, *)
    private func host(_ document: SharedSource) throws -> (NSWindow, NSView, [CodeTextView]) {
        let view = NSHostingView(rootView: DocumentViews(document: document))
        view.frame = NSRect(x: 0, y: 0, width: 360 * CGFloat(document.views.count), height: 240)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let found = editors(in: view)
        try #require(found.count == document.views.count)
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

    /// Several frames without a condition: long enough for a deferred
    /// native replacement or selection publish to run.
    private func idle(_ view: NSView) async throws {
        for _ in 0..<6 { try await settle(view) }
    }

    @Test func twoViewsOfOneSessionMakeExactlyOneRevisionPerEdit() async throws {
        guard #available(macOS 27, *) else {
            Issue.record("Run this integration test on macOS 27 or later")
            return
        }
        let original = "let key = key\n"
        let document = SharedSource(original, views: 2)
        let session = document.session
        let service = EditCounter()
        try await session.start(service)
        let (window, view, found) = try host(document)
        defer { window.close() }
        let (left, right) = (found[0], found[1])
        try await idle(view)

        // Independent selections: each view keeps its own.
        left.setSelectedRange(NSRange(location: 10, length: 3))
        right.setSelectedRange(NSRange(location: 4, length: 3))
        try await idle(view)
        #expect(left.selectedRange() == NSRange(location: 10, length: 3))
        #expect(right.selectedRange() == NSRange(location: 4, length: 3))
        #expect(session.source.revision == 0)

        // Typing in the left view: one revision, one service edit, one host
        // write. The right view shows the text without reporting an edit.
        #expect(window.makeFirstResponder(left))
        let undo = try #require(left.undoManager)
        undo.removeAllActions()
        left.insertText("value", replacementRange: NSRange(location: 10, length: 3))
        #expect(session.source.revision == 1 && service.edits == 1 && document.writes == 1, "\(document.history)")
        let edited = "let key = value\n"
        #expect(document.text == edited && session.source.text == edited)

        // A completion begun in the left view survives the right view
        // catching up: that view's selection publish touches only its own
        // requests.
        let leftRequest = try #require(document.views[0].begin(.completion, at: 15))
        try await settle(view) { right.string == edited }
        try await idle(view)
        #expect(session.source.revision == 1 && service.edits == 1 && document.writes == 1, "\(document.history)")
        #expect(session.accepts(leftRequest))

        // A cursor move in the right view leaves the left request alone.
        let rightRequest = try #require(document.views[1].begin(.hover, at: 0))
        right.setSelectedRange(NSRange(location: 0, length: 3))
        try await settle(view) { !session.accepts(rightRequest) }
        #expect(session.accepts(leftRequest))

        // Undo and redo: one revision each, both views follow.
        left.breakUndoCoalescing()
        try #require(undo.canUndo)
        undo.undo()
        #expect(document.text == original)
        #expect(session.source.revision == 2 && service.edits == 2)
        try await settle(view) { right.string == original }
        try await idle(view)
        #expect(session.source.revision == 2 && service.edits == 2)
        try #require(undo.canRedo)
        undo.redo()
        try await settle(view) { right.string == edited }
        try await idle(view)
        #expect(session.source.revision == 3 && service.edits == 3 && document.writes == 3, "\(document.history)")

        // An edit in the right view is equally one revision.
        #expect(window.makeFirstResponder(right))
        right.insertText("// ", replacementRange: NSRange(location: 0, length: 0))
        try await settle(view) { left.string == "// " + edited }
        try await idle(view)
        #expect(session.source.revision == 4 && service.edits == 4 && document.writes == 4, "\(document.history)")
        #expect(session.source.text == document.text)

        // Detaching the inactive left view keeps the right view's request.
        let active = try #require(document.views[1].begin(.completion, at: 3))
        document.views[0].detach()
        #expect(session.accepts(active))
        #expect(document.views[0].begin(.completion, at: 0) == nil)
        try await session.close()
    }

    @Test func nativeAcceptanceIsOneUndoableRevisionAndAVetoChangesNothing() async throws {
        guard #available(macOS 27, *) else {
            Issue.record("Run this integration test on macOS 27 or later")
            return
        }
        let document = SharedSource("pr!\n", views: 1)
        let session = document.session
        let service = EditCounter()
        try await session.start(service)
        let (window, view, found) = try host(document)
        defer { window.close() }
        let editor = try #require(found.first)
        #expect(window.makeFirstResponder(editor))
        let undo = try #require(editor.undoManager)
        undo.removeAllActions()
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        try await idle(view)

        let candidate = CodeCompletion(label: "print", range: NSRange(location: 0, length: 2),
                                       insertText: "print(${1:x})$0", isSnippet: true)
        let request = try #require(document.views[0].begin(.completion, at: 2))
        let offer = CompletionOffer(candidates: [candidate], request: request)

        // A replacement whose expected text no longer matches is a veto:
        // no edit, no revision, no undo step.
        document.replacement = CodeTextReplacement(range: NSRange(location: 0, length: 2), with: "print(x)",
                                                   expecting: "pX", actionName: "Completion")
        try await idle(view)
        #expect(document.text == "pr!\n" && session.source.revision == 0 && service.edits == 0)
        #expect(!undo.canUndo)

        // Accept: the engine expands the snippet once, the native view
        // applies it as one undoable edit.
        let accepted = try #require(offer.accept(offer.entries[0], in: session))
        #expect(accepted.isCurrent(in: session))
        document.replacement = CodeTextReplacement(range: accepted.range, with: accepted.replacement,
                                                   expecting: accepted.expectedText, actionName: "Completion")
        try await settle(view) { document.text == "print(x)!\n" }
        try await idle(view)
        #expect(session.source.revision == 1 && service.edits == 1 && document.writes == 1, "\(document.history)")
        #expect(editor.string == "print(x)!\n")
        #expect(offer.accept(offer.entries[0], in: session) == nil)
        editor.setSelectedRange(accepted.stops[0])
        #expect(editor.selectedText == "x")

        // Undo and redo: one revision and one service edit each.
        editor.breakUndoCoalescing()
        try #require(undo.canUndo)
        undo.undo()
        try await idle(view)
        #expect(document.text == "pr!\n" && session.source.revision == 2 && service.edits == 2)
        try #require(undo.canRedo)
        undo.redo()
        try await idle(view)
        #expect(document.text == "print(x)!\n" && session.source.revision == 3 && service.edits == 3)

        // An offer from before the undo cannot apply.
        #expect(!accepted.isCurrent(in: session))
        try await session.close()
    }
}

@available(macOS 27, *)
private extension CodeTextView {
    var selectedText: String { (string as NSString).substring(with: selectedRange()) }
}
#endif
