// SPDX-License-Identifier: Apache-2.0
#if os(macOS)
import AppKit
import MarkdownSession
import SwiftHighlightEditor
import SwiftUI
import Testing
@testable import BlockPilot

@Suite(.serialized)
@MainActor
struct AppKitTests {
    private func editors(in view: NSView) -> [CodeTextView] {
        if let text = view as? CodeTextView { return [text] }
        return view.subviews.flatMap { editors(in: $0) }
    }

    private func focusedEditor(in view: NSView, excluding old: CodeTextView? = nil) async throws -> CodeTextView {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            view.layoutSubtreeIfNeeded()
            let visible = editors(in: view)
            if visible.count == 1, let text = visible.first, text !== old,
               view.window?.firstResponder === text { return text }
            try await Task.sleep(for: .milliseconds(16))
        } while ContinuousClock.now < deadline
        struct MissingFocus: Error {}
        throw MissingFocus()
    }

    @Test func markedTextAndCaretTransferThroughActualRows() async throws {
        let prefix = "\u{FEFF}# Title\r\n\r\n"
        let suffix = "\r\n\r\n🌙 Moon.\r\n"
        let page = try await BlockDocument(source: prefix + "Orbit." + suffix)
        let model = page.model
        let rows = model.rows.map(\.id)
        try #require(rows.count == 3)
        await model.activate(rows[1])
        let view = NSHostingView(rootView: BlockPage(document: page))
        view.frame = NSRect(x: 0, y: 0, width: 680, height: 480)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        let native = try await focusedEditor(in: view)
        #expect(native.textLayoutManager != nil)
        #expect(native.selectedRange().location == 0)
        native.setMarkedText("ka", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: 0, length: 5))
        try #require(native.hasMarkedText())
        #expect(model.activeBlock == rows[1])
        let provisional = try #require(await page.session.snapshot)
        #expect(provisional.revision.number == 1)
        #expect(provisional.source.bytes == Array((prefix + "Orbit." + suffix).utf8))
        native.insertText("かな", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!native.hasMarkedText())
        #expect(native.string == "かな.")
        #expect(model.draft == "かな.")
        native.setSelectedRange(NSRange(location: 1, length: 0))
        native.moveDown(nil)
        try #require(model.activeBlock == rows[2])
        await model.settle()
        let next = try await focusedEditor(in: view, excluding: native)
        #expect(next.string == "🌙 Moon.")
        // Column 1 lies inside the surrogate pair on the next line.
        #expect(next.selectedRange() == NSRange(location: 0, length: 0))
        #expect(model.lastError == nil)
        let saved = try #require(await page.session.snapshot)
        #expect(saved.revision.number == 2)
        #expect(saved.source.bytes == Array((prefix + "かな." + suffix).utf8))
        next.moveUp(nil)
        let back = try await focusedEditor(in: view, excluding: next)
        #expect(model.activeBlock == rows[1])
        #expect(back.string == "かな.")
        back.cancelOperation(nil)
        await model.settle()
        #expect(model.activeBlock == nil)
        let final = try #require(await page.session.snapshot)
        #expect(final.revision == saved.revision)
        print("AppKit | marked text, committed kana, Down, Up and Escape | one document write")
    }
    @Test func fencedLanguageFeedbackReachesTheNativeEditor() async throws {
        let page = try await BlockDocument(source: "~~~katex\n\\frac{a}{\n~~~\n\nNext.\n")
        await page.model.activate(try #require(page.model.rows.first).id)
        let view = NSHostingView(rootView: BlockPage(document: page))
        view.frame = NSRect(x: 0, y: 0, width: 680, height: 480)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        let native = try await focusedEditor(in: view)
        try await verifyNativeFence(page, native)
    }
}
#endif
