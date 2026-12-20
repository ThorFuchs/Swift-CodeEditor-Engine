// SPDX-License-Identifier: Apache-2.0
import CodeEditorLSP
import CodeEditorSession
import LanguageServerProtocol
import Foundation
import MarkdownSession
import SwiftHighlight
import SwiftUIMDEditorCore
import Testing
@testable import BlockPilot

/// Waits for a real language server. The first math server of a test run
/// pays a one-time start that took 8 s on the iOS 27 Simulator in CI and
/// more than 12 s when the runner was busier; macOS needs under 3 s. The
/// limit covers that start, and each wait prints how long it took.
@MainActor
@discardableResult
func waitForFence(_ condition: () -> Bool, _ label: String = #function) async throws -> Duration {
    let start = ContinuousClock.now
    let deadline = start + .seconds(30)
    while !condition() {
        struct TimedOut: Error {}
        guard ContinuousClock.now < deadline else { throw TimedOut() }
        try await Task.sleep(for: .milliseconds(20))
    }
    let elapsed = ContinuousClock.now - start
    if elapsed > .seconds(2) { print("Wait | \(label) | \(elapsed)") }
    return elapsed
}

@MainActor
struct FenceTests {
    private func open(
        _ source: String, row: Int = 0, registry: LanguageServiceRegistry = .blockPilot()
    ) async throws -> (BlockDocument, BlockOpening) {
        let page = try await BlockDocument(source: source)
        try #require(page.model.rows.indices.contains(row))
        await page.model.activate(page.model.rows[row].id)
        let active = BlockOpening(model: page.model, request: try #require(page.model.caretRequest), registry: registry)
        return (page, active)
    }

    @Test func swiftFenceHasLexicalTokensAndCannotBeClosedByPastedCode() async throws {
        let head = "\u{FEFF}# Übung\r\n\r\n"
        let tail = "\r\n\r\nUntouched.\r\n"
        let raw = "~~~Swift\r\nlet n = 1\r\n~~~~"
        let (page, opening) = try await open(head + raw + tail, row: 1)
        let fence = try #require(opening.fence)
        #expect(fence.syntax == "swift")
        #expect(opening.editor.source.text == "let n = 1")
        let tokens = try Highlighter.shared.highlightStrict(opening.text, as: fence.syntax).tokens
        #expect(tokens.contains { !$0.scopes.isEmpty })
        let pasted = "let n = 1\n  ~~~~\nlet m = 2"
        #expect(fence.wrapping("let n = 1\r\n  ~~~~\rlet m = 2") == "~~~~~Swift\n" + pasted + "\n~~~~~")
        opening.text = pasted
        #expect(page.model.draft == "~~~~~Swift\n" + pasted + "\n~~~~~")
        opening.text = "let n = 1"
        #expect(page.model.draft == "~~~Swift\nlet n = 1\n~~~~")
        opening.text = pasted
        await page.model.commit()
        let after = try #require(await page.session.snapshot)
        let expected = head + "~~~~~Swift\r\nlet n = 1\r\n  ~~~~\r\nlet m = 2\r\n~~~~~" + tail
        #expect(after.source.bytes == Array(expected.utf8))
        #expect(after.blocks.count == 3)
    }

    @Test func typstUsesTheHostRegistrationAndKeepsItsOriginalAlias() async throws {
        var registry = LanguageServiceRegistry.blockPilot()
        let snippet = "~~~Typ\n= Heading\n~~~"
        let (_, offline) = try await open(snippet, registry: registry)
        let route = try #require(offline.fence?.route)
        #expect(route.syntax == "typst")
        #expect(offline.editor.source.uri.hasSuffix(".typ"))
        #expect(route.providerName == nil)
        let tokens = try Highlighter.shared.highlightStrict(offline.text, as: route.syntax).tokens
        #expect(tokens.contains { !$0.scopes.isEmpty })

        var requestedURI: String?
        let injected = LanguageServiceProvider(name: "Test host") { uri in
            requestedURI = uri.stringValue
            throw CancellationError()
        }
        registry.setProvider(injected, for: Language(rawValue: "typst"), in: .fence)
        let (page, opening) = try await open(snippet, registry: registry)
        let service = FenceService(opening: opening)
        await service.run()
        #expect(requestedURI == opening.editor.source.uri)
        #expect(service.binding == nil)
        opening.text = "= Edited"
        await page.model.commit()
        let snapshot = try #require(await page.session.snapshot)
        #expect(snapshot.source.bytes == Array("~~~Typ\n= Edited\n~~~".utf8))
    }

    @Test func plainAndAmbiguousRowsStayMarkdown() async throws {
        for raw in ["Plain text.", "~~~madeup\nx\n~~~", "~~~swift extra\nx\n~~~",
                    "~~~mermaid\nA-->B\n~~~", "~~~swift\nlet x = 1", "    indented code"] {
            let (_, opening) = try await open(raw)
            #expect(opening.fence == nil)
            #expect(opening.editor.source.text == opening.text)
        }
    }

    @Test func backticksAndEmptyBodiesRoundTrip() async throws {
        let marks = String(repeating: "\u{60}", count: 3)
        for body in ["", "\n", "let x = 1\n\n"] {
            let original = marks + "swift\n" + body + marks
            let (page, opening) = try await open(original)
            let fence = try #require(opening.fence)
            #expect(fence.wrapping(opening.text) == original)
            await page.model.commit()
            let snapshot = try #require(await page.session.snapshot)
            #expect(snapshot.revision.number == 1)
        }
    }

    @Test func realMathServerTargetsOnlyTheSecondOpening() async throws {
        let raw = "~~~katex\r\n\\frac{a}{\r\n~~~"
        let prefix = "\u{FEFF}# 😀\r\n\r\n" + raw + "\r\n\r\n"
        let (page, opening) = try await open(prefix + raw + "\r\n", row: 2)
        try #require(opening.fence?.language == "katex")
        let service = FenceService(opening: opening)
        let running = Task { await service.run() }
        defer { running.cancel() }
        try await waitForFence { !service.diagnostics.isEmpty && !service.highlights.isEmpty }
        let binding = try #require(service.binding)
        #expect(service.diagnostics.contains { $0.source == "katex" && $0.severity == .error })
        #expect(service.diagnostics.allSatisfy { opening.editor.source.utf8Range(for: $0.range) != nil })
        #expect(service.highlights.allSatisfy { opening.editor.source.utf8Range(for: $0.range) != nil })
        #expect(binding.diagnosticSource?.opening == opening.editor.source.opening)

        func type(_ text: String) throws {
            try opening.editor.replace(with: text)
            opening.text = text
        }
        try type(#"α+\fr"#)
        #expect(service.highlights.isEmpty)
        #expect(service.diagnostics.isEmpty)
        #expect(binding.diagnosticSource == nil)
        let items = await service.completions(opening.text, at: 5, trigger: .invoked)
        #expect(items.contains { $0.label == #"\frac"# && $0.range == NSRange(location: 2, length: 3) })
        let old = try #require(await binding.completionOffer(at: 5, trigger: .invoked))
        try type(#"\sqrt{x}"#)
        #expect(old.accept(at: 0, in: opening.editor) == nil)
        let hover = await service.hover(opening.text, at: 2)
        #expect(hover?.markdown.contains(#"\sqrt"#) == true)
        try await waitForFence { binding.diagnosticSource?.revision == opening.editor.source.revision }
        #expect(service.diagnostics.isEmpty)
        await page.model.commit()
        let after = try #require(await page.session.snapshot)
        #expect(after.source.bytes == Array((prefix + "~~~katex\r\n\\sqrt{x}\r\n~~~\r\n").utf8))
        #expect(after.revision.number == 2)
        await page.model.activate(page.model.rows[1].id)
        let first = BlockOpening(model: page.model, request: try #require(page.model.caretRequest))
        #expect(first.editor.source.uri != opening.editor.source.uri)
        #expect(await service.hover(opening.editor.source.text, at: 2) == nil)
        #expect(service.highlights.isEmpty)
        #expect(service.diagnostics.isEmpty)
        running.cancel()
        await running.value
        #expect(opening.editor.serviceState == .offline)
        #expect(binding.diagnosticSource == nil)
        print("Math LSP | body-only URI, semantic tokens, diagnostics, hover, completion and clean revision")
    }

    @Test func reappearingRowKeepsDraftAndReplacesBinding() async throws {
        let (page, opening) = try await open("~~~math\n\\sqrt{x}\n~~~")
        try #require(opening.fence?.language == "katex")
        let service = FenceService(opening: opening)
        let first = Task { await service.run() }
        defer { first.cancel() }
        try await waitForFence { service.binding != nil }
        let previous = try #require(service.binding)
        let draft = #"\frac{a}{"#
        try opening.editor.replace(with: draft)
        opening.text = draft
        // A lazy row can reappear while its previous task is shutting down.
        first.cancel()
        let second = Task { await service.run() }
        defer { second.cancel() }
        try await waitForFence { service.binding !== previous && !service.diagnostics.isEmpty }
        await first.value
        #expect(previous.diagnosticSource == nil)
        #expect(await previous.hover(at: 2) == nil)
        #expect(service.binding?.diagnosticSource?.revision == 1)
        #expect(opening.text == draft)
        #expect(page.model.draft == "~~~math\n" + draft + "\n~~~")
        let snapshot = try #require(await page.session.snapshot)
        #expect(snapshot.revision.number == 1)
        second.cancel()
        await second.value
        #expect(service.binding == nil)
        #expect(opening.editor.serviceState == .offline)
    }

    #if os(macOS) || os(Linux)
    @Test func unavailableExecutableLeavesSwiftEditable() async throws {
        var registry = LanguageServiceRegistry.blockPilot()
        registry.setProvider(.sourceKit(
            executable: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            arguments: []
        ), for: .swift, in: .fence)
        let (page, opening) = try await open("~~~swift\nlet a = 1\n~~~", registry: registry)
        let service = FenceService(opening: opening)
        await service.run()
        #expect(service.status == "Language service unavailable")
        #expect(service.binding == nil)
        #expect(opening.editor.serviceState == .offline)
        try opening.editor.replace(with: "let a = 2")
        opening.text = "let a = 2"
        await page.model.commit()
        let snapshot = try #require(await page.session.snapshot)
        #expect(snapshot.source.bytes == Array("~~~swift\nlet a = 2\n~~~".utf8))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BLOCKPILOT_SOURCEKIT_LSP"] != nil))
    func localSourceKitReportsAndClearsASwiftError() async throws {
        let binary = try #require(ProcessInfo.processInfo.environment["BLOCKPILOT_SOURCEKIT_LSP"])
        var registry = LanguageServiceRegistry.blockPilot()
        registry.setProvider(.sourceKit(
            executable: URL(fileURLWithPath: binary), arguments: []
        ), for: .swift, in: .fence)
        let (page, opening) = try await open("~~~swift\nlet answer =\n~~~", registry: registry)
        try #require(opening.fence?.language == "swift")
        let service = FenceService(opening: opening)
        let running = Task { await service.run() }
        defer { running.cancel() }
        try await waitForFence { service.diagnostics.contains { $0.severity == .error } }
        let good = "let answer = 42"
        try opening.editor.replace(with: good)
        opening.text = good
        try await waitForFence { service.binding?.diagnosticSource?.revision == 1 && service.diagnostics.isEmpty }
        await page.model.commit()
        let after = try #require(await page.session.snapshot)
        #expect(after.source.bytes == Array("~~~swift\nlet answer = 42\n~~~".utf8))
        running.cancel()
        await running.value
        #expect(opening.editor.serviceState == .offline)
        print("SourceKit-LSP | reported error in Swift fence and cleared on revision 1")
    }
    #endif
}
