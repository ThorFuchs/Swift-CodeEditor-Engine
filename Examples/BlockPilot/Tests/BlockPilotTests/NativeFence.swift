// SPDX-License-Identifier: Apache-2.0
#if os(macOS) || os(iOS)
import Foundation
import MarkdownSession
import SwiftHighlight
import SwiftHighlightEditor
import SwiftUIMDEditorCore
import Testing
@testable import BlockPilot

@MainActor
func verifyNativeFence(_ page: BlockDocument, _ native: CodeTextView) async throws {
    #expect(native.textLayoutManager != nil)
    #expect(native.language == "latex")
    try #require(native.string == #"\frac{a}{"#)
    try await waitForFence { !native.diagnostics.isEmpty && !native.semanticHighlights.isEmpty }
    #expect(native.diagnostics.first?.source == "katex")
    #expect(native.replaceText(in: NSRange(location: 0, length: native.string.utf16.count), with: #"α+\fr"#))
    let complete = try #require(native.completionProvider)
    let choices = await complete(native.string, 5, .invoked)
    #expect(choices.contains { $0.label == #"\frac"# && $0.range == NSRange(location: 2, length: 3) })
    #expect(native.replaceText(in: NSRange(location: 0, length: 5), with: #"\sqrt{x}"#))
    let hover = try #require(native.hoverProvider)
    let result = await hover(native.string, 2)
    #expect(result?.markdown.contains(#"\sqrt"#) == true)
    try await waitForFence { native.diagnostics.isEmpty && !native.semanticHighlights.isEmpty }
    let before = try #require(await page.session.snapshot)
    #expect(before.revision.number == 1)
    await page.model.commit()
    let after = try #require(await page.session.snapshot)
    #expect(after.revision.number == 2)
    #expect(after.source.bytes == Array("~~~katex\n\\sqrt{x}\n~~~\n\nNext.\n".utf8))
    print("Native KaTeX | diagnostics and tokens on TextKit, completion at 2..<5, hover, one write")
}
#endif
