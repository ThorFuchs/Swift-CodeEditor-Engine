// SPDX-License-Identifier: Apache-2.0
import CodeEditorDiff
import CodeEditorLSP
import CodeEditorSession
import Foundation
import LanguageServerProtocol
import SwiftHighlight
import SwiftLSP
import Synchronization
import Testing

/// A deterministic server behind the real Swift-LSP client, protocol codec
/// and transport. A hover echoes only the text actually received for its URI.
final class EchoServer: LanguageServerHandler {
    let shutdowns = Mutex(0)
    let languages = Mutex<[DocumentURI: String]>([:])
    let texts = Mutex<[DocumentURI: String]>([:])
    let receivedHover = AsyncStream<DocumentURI>.makeStream()
    let releaseHover = AsyncStream<Void>.makeStream()

    func handle(_ request: any _RequestType, connection: LanguageClientConnection) async -> LSPResult<any ResponseType> {
        switch request {
        case is InitializeRequest:
            return .success(InitializeResult(capabilities: ServerCapabilities(
                textDocumentSync: .kind(.incremental), hoverProvider: .bool(true)
            )))
        case let hover as HoverRequest:
            let value = texts.withLock { $0[hover.textDocument.uri] } ?? "missing"
            if value == "defer this response" {
                receivedHover.continuation.yield(hover.textDocument.uri)
                for await _ in releaseHover.stream { break }
            }
            let content = MarkupContent(kind: .plaintext, value: value)
            return .success(HoverResponse(contents: .markupContent(content), range: nil))
        case is ShutdownRequest:
            shutdowns.withLock { $0 += 1 }
            return .success(VoidResponse())
        default:
            return .failure(.methodNotFound(type(of: request).method))
        }
    }

    func handle(_ notification: any NotificationType, connection: LanguageClientConnection) async {
        switch notification {
        case let message as DidOpenTextDocumentNotification:
            languages.withLock { $0[message.textDocument.uri] = message.textDocument.language.rawValue }
            texts.withLock { $0[message.textDocument.uri] = message.textDocument.text }
        case let message as DidChangeTextDocumentNotification:
            texts.withLock { documents in
                let uri = message.textDocument.uri
                guard var current = documents[uri] else { return }
                for edit in message.contentChanges {
                    if let span = edit.range {
                        let range = TextLineIndex(current).range(of: span)
                        current = (current as NSString).replacingCharacters(in: range, with: edit.text)
                    } else {
                        current = edit.text
                    }
                }
                documents[uri] = current
            }
        case let message as DidCloseTextDocumentNotification:
            texts.withLock { $0[message.textDocument.uri] = nil }
        default: break
        }
    }
}

@MainActor
struct IntegrationTests {
    @Test func sharedConnectionRoutesAndFlushesTheEditedURI() async throws {
        let (clientEnd, serverEnd) = InMemoryTransport.pair()
        let handler = EchoServer()
        let server = LanguageClientConnection(transport: serverEnd, handler: handler)
        let run = Task { try await server.run() }
        let client = LanguageServerConnection(transport: clientEnd)
        try await client.start()
        let diagnostics = DiagnosticsStore()
        await diagnostics.observe(client)
        let result = try await client.initialize(InitializeRequest(
            rootURI: nil, capabilities: ClientCapabilities(), workspaceFolders: nil
        ))
        let main = EditorSession(uri: "file:///main.swift", text: "main")
        let part = EditorSession(uri: "file:///part.swift", text: "abcde")
        let primary = try await LanguageBinding.attach(
            to: main, language: .swift, connection: client,
            capabilities: result.capabilities, diagnostics: diagnostics
        )
        let secondary = try await LanguageBinding.attach(
            to: part, language: .swift, connection: client,
            capabilities: result.capabilities, diagnostics: diagnostics
        )

        // No sleep. An immediate request has to wait for prior edits.
        try part.replace(with: "abc")
        #expect(await secondary.hover(at: 1)?.markdown == "abc")
        #expect(await primary.hover(at: 1)?.markdown == "main")
        try part.replace(with: "a😀\r\nbc", editedRange: NSRange(location: 1, length: 4))
        try part.replace(with: "a😀\r\nbD", editedRange: NSRange(location: 6, length: 1))
        _ = await secondary.hover(at: 6)
        let uri = try DocumentURI(string: part.source.uri)
        let received = handler.texts.withLock { $0[uri] }
        #expect(received == part.source.text)

        // Hold the real response until the text has returned to the same
        // bytes. A comparison of strings alone would accept this response.
        try part.replace(with: "defer this response")
        let delayed = Task {
            defer { handler.receivedHover.continuation.finish() }
            return await secondary.hover(at: 1)
        }
        var events = handler.receivedHover.stream.makeAsyncIterator()
        let receivedURI = await events.next()
        #expect(receivedURI == uri)
        try part.replace(with: "other")
        try part.replace(with: "defer this response")
        handler.releaseHover.continuation.finish()
        #expect(await delayed.value == nil)
        try await part.close()
        #expect(await secondary.hover(at: 0) == nil)
        #expect(await primary.hover(at: 0)?.markdown == "main")
        try await main.close()
        try await client.shutdown()
        #expect(try await run.value)
        #expect(handler.texts.withLock { $0.isEmpty })
    }

    @Test func diffPreservesHighlightsAndRejectsLateBaseOrEdit() throws {
        let session = EditorSession(uri: "file:///example.swift", text: "let x = 2\n")
        session.setComparisonBase("let x = 1\n")
        let input = try #require(session.comparison())
        let result = ChangeBars(input)
        let existing = CodeLineDecorations(highlightedLines: [1])
        let output = try #require(result.decorations(in: session, preserving: existing))
        #expect(output.highlightedLines == [1])
        #expect(output.diffMarkers[1] == .changed)
        session.setComparisonBase(session.source.text)
        #expect(result.decorations(in: session) == nil)
        let next = ChangeBars(try #require(session.comparison()))
        #expect(next.decorations(in: session)?.isEmpty == true)
        try session.replace(with: "let x = 3\n")
        #expect(next.decorations(in: session) == nil)
    }

    @Test func headlessHighlightingUsesTheSameSnapshot() throws {
        let session = EditorSession(uri: "file:///sample.swift", text: "let value = 42")
        let source = session.source
        let result = try Highlighter.shared.highlightStrict(source.text, as: "swift")
        #expect(!result.tokens.isEmpty)
        #expect(session.isCurrent(source))
        try session.replace(with: "let value = 43")
        #expect(!session.isCurrent(source))
    }
}

@MainActor
struct RegistryTests {
    @Test func resolutionIsScopedAndDoesNotStartAServer() throws {
        var registry = LanguageServiceRegistry()
        let provider = LanguageServiceProvider(name: "Project") { _ in
            Issue.record("Lookup must never open a transport")
            throw CancellationError()
        }
        registry.setProvider(provider, for: .swift, in: .document)
        let saved = try #require(registry.resolve(.fileExtension("SWIFT")))
        #expect(saved.providerName == "Project")
        #expect(registry.resolve(.language("Swift"))?.language == .swift)
        let embedded = try #require(registry.resolve(.fence("Swift")))
        #expect(embedded.syntax == "swift")
        #expect(embedded.providerName == nil)
        registry.setProvider(nil, for: .swift, in: .document)
        #expect(registry.resolve(.language("swift"))?.providerName == nil)
        #expect(saved.providerName == "Project")

        for name in ["math", "KaTeX", "tex-math"] {
            let route = try #require(registry.resolve(.fence(name)))
            #expect(route.language.rawValue == "katex")
            #expect(route.syntax == "latex")
            #expect(route.fileExtension == "katex")
        }
        #expect(registry.resolve(.fileExtension("md"))?.language == .markdown)
        #expect(registry.resolve(.language("objectivec"))?.language == .objective_c)
        #expect(registry.resolve(.fence("js"))?.syntax == "javascript")
        #expect(registry.resolve(.fence("swift --plugin")) == nil)
        #expect(registry.resolve(.fence("/tmp/server")) == nil)
        #expect(registry.resolve(.fence("unregistered-language")) == nil)
    }

    @Test func typstRoutesBorrowAHostSessionAcrossDocumentAndFence() async throws {
        // This is a protocol test with an echo server, not a Typst compiler.
        let (clientEnd, serverEnd) = InMemoryTransport.pair()
        let handler = EchoServer()
        let server = LanguageClientConnection(transport: serverEnd, handler: handler)
        let run = Task { try await server.run() }
        let client = LanguageServerConnection(transport: clientEnd)
        try await client.start()
        let diagnostics = DiagnosticsStore()
        await diagnostics.observe(client)
        let result = try await client.initialize(InitializeRequest(
            rootURI: nil, capabilities: .swiftLSP, workspaceFolders: nil
        ))
        let shared = LanguageServiceProvider(
            name: "Test Typst host", sharing: client,
            capabilities: result.capabilities, diagnostics: diagnostics
        )
        let typst = Language(rawValue: "typst")
        var registry = LanguageServiceRegistry()
        registry.setProvider(shared, for: typst, in: .document)
        registry.setProvider(shared, for: typst, in: .fence)
        let document = try #require(registry.resolve(.fileExtension("typ")))
        let fence = try #require(registry.resolve(.fence("Typ")))
        #expect(document.language == typst)
        #expect(fence.language == typst)
        #expect(fence.syntax == "typst")
        #expect(fence.fileExtension == "typ")
        let main = EditorSession(uri: "file:///main.typ", text: "= Main")
        let block = EditorSession(uri: "file:///block.typ", text: "= Block")
        try await document.withBinding(to: main) { primary in
            try await fence.withBinding(to: block) { secondary in
                let response = await secondary.hover(at: 1)
                #expect(response?.markdown == "= Block")
                try block.replace(with: "= Edited")
                #expect(await secondary.hover(at: 1)?.markdown == "= Edited")
            }
            #expect(block.serviceState == .offline)
            #expect(await primary.hover(at: 1)?.markdown == "= Main")
            let open = handler.texts.withLock { $0 }
            #expect(open.count == 1)
        }
        #expect(main.serviceState == .offline)
        #expect(await client.isClosed == false)
        try await client.shutdown()
        #expect(try await run.value)
        let received = handler.languages.withLock { $0 }
        #expect(received.count == 2)
        #expect(received.values.allSatisfy { $0 == "typst" })
        #expect(handler.texts.withLock { $0.isEmpty })
    }

    @Test func throwingOperationClosesItsOwnServerAndAllowsRetry() async throws {
        enum Expected: Error { case exit }
        var registry = LanguageServiceRegistry()
        let source = EditorSession(uri: "file:///sample.js", text: "let i = 0")
        for _ in 0..<2 {
            let (clientEnd, serverEnd) = InMemoryTransport.pair()
            let handler = EchoServer()
            let server = LanguageClientConnection(transport: serverEnd, handler: handler)
            let run = Task { try await server.run() }
            let client = LanguageServerConnection(transport: clientEnd)
            let provider = LanguageServiceProvider(name: "JavaScript") { uri in
                #expect(uri.stringValue == source.source.uri)
                return client
            }
            registry.setProvider(provider, for: Language(rawValue: "javascript"), in: .fence)
            let route = try #require(registry.resolve(.fence("js")))
            do {
                try await route.withBinding(to: source) { binding in
                    #expect(await binding.hover(at: 0)?.markdown == source.source.text)
                    throw Expected.exit
                }
                Issue.record("The operation's error was lost")
            } catch Expected.exit {}
            #expect(source.serviceState == .offline)
            #expect(await client.isClosed)
            #expect(try await run.value)
        }
    }
}
