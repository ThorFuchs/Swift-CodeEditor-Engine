// SPDX-License-Identifier: Apache-2.0
#if os(iOS)
import MarkdownSession
import SwiftHighlightEditor
import SwiftUI
import Testing
import UIKit
@testable import BlockPilot

@Suite(.serialized)
@MainActor
struct UIKitTests {
    private func editors(in view: UIView) -> [CodeTextView] {
        if let text = view as? CodeTextView { return [text] }
        return view.subviews.flatMap { editors(in: $0) }
    }

    private func editor(in view: UIView, excluding old: CodeTextView? = nil) async throws -> CodeTextView {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            view.layoutIfNeeded()
            let visible = editors(in: view)
            if visible.count == 1, let text = visible.first, text !== old { return text }
            try await Task.sleep(for: .milliseconds(16))
        } while ContinuousClock.now < deadline
        struct MissingRow: Error {}
        throw MissingRow()
    }

    @Test func mobileBlockUsesTextKitAndCommitsOnlyFinalText() async throws {
        let prefix = "\u{FEFF}# Übung\r\n\r\n😀 "
        let suffix = "\r\n\r\nNext.\r\n"
        let page = try await BlockDocument(source: prefix + "one." + suffix)
        let model = page.model
        let rows = model.rows.map(\.id)
        try #require(rows.count == 3)
        await model.activate(rows[1])
        let host = UIHostingController(rootView: BlockPage(document: page))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 720))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let native = try await editor(in: host.view)
        #expect(native.textLayoutManager != nil)
        #expect(native.string == "😀 one.")
        native.selectedRange = NSRange(location: "😀 ".utf16.count, length: 3)
        native.setMarkedText("ka", selectedRange: NSRange(location: 2, length: 0))
        try #require(native.markedTextRange != nil)
        let initial = try #require(await page.session.snapshot)
        #expect(initial.revision.number == 1)
        #expect(initial.source.bytes == Array((prefix + "one." + suffix).utf8))
        native.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0))
        native.unmarkText()
        #expect(native.markedTextRange == nil)
        #expect(native.string == "😀 かな.")
        #expect(model.draft == "😀 かな.")
        // UIKit does not emit the AppKit boundary callback. The host
        // selects the next block through the same navigation model.
        try #require(model.perform(.crossEdge(.bottom, column: 2)))
        await model.settle()
        let next = try await editor(in: host.view, excluding: native)
        #expect(next.string == "Next.")
        #expect(model.activeBlock == rows[2])
        let saved = try #require(await page.session.snapshot)
        #expect(saved.revision.number == 2)
        #expect(saved.source.bytes == Array((prefix + "かな." + suffix).utf8))
        next.selectedRange = NSRange(location: 0, length: 4)
        next.insertText("Discard")
        #expect(model.draft == "Discard.")
        model.cancel()
        await model.settle()
        let final = try #require(await page.session.snapshot)
        #expect(final.revision == saved.revision)
        #expect(final.source.bytes == saved.source.bytes)
        print("UIKit | hosted Markdown block, TextKit 2, marked text and discard | one document write")
    }
    @Test func fencedLanguageFeedbackReachesTheNativeEditor() async throws {
        let page = try await BlockDocument(source: "~~~katex\n\\frac{a}{\n~~~\n\nNext.\n")
        await page.model.activate(try #require(page.model.rows.first).id)
        let host = UIHostingController(rootView: BlockPage(document: page))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 720))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let native = try await editor(in: host.view)
        try await verifyNativeFence(page, native)
    }
}
#endif
