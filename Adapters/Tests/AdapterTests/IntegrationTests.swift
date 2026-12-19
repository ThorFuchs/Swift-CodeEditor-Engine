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
private final class EchoServer: LanguageServerHandler {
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
            return .success(VoidResponse())
        default:
            return .failure(.methodNotFound(type(of: request).method))
        }
    }

    func handle(_ notification: any NotificationType, connection: LanguageClientConnection) async {
        switch notification {
        case let message as DidOpenTextDocumentNotification:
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
