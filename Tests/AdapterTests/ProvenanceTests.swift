// SPDX-License-Identifier: Apache-2.0
#if LSP
@testable import CodeEditorLSP
import CodeEditorSession
import Foundation
import LanguageServerProtocol
import SwiftHighlight
import SwiftLSP
import Synchronization
import Testing

/// Records every byte the client writes, to check the JSON-RPC encoding.
private final class RecordingTransport: LSPTransport {
    let inner: InMemoryTransport
    let sent = Mutex(Data())
    init(_ inner: InMemoryTransport) { self.inner = inner }
    func open() async throws -> AsyncThrowingStream<Data, any Error> { try await inner.open() }
    func send(_ data: Data) async throws {
        sent.withLock { $0.append(data) }
        try await inner.send(data)
    }
    func close() async { await inner.close() }
}

/// One echo server on an in-memory transport. The test publishes
/// diagnostics directly from the server end.
@MainActor
private struct Harness {
    let handler = EchoServer()
    let server: LanguageClientConnection
    let client: LanguageServerConnection
    let run: Task<Bool, any Error>
    let recorder: RecordingTransport

    init() {
        let (clientEnd, serverEnd) = InMemoryTransport.pair()
        recorder = RecordingTransport(clientEnd)
        server = LanguageClientConnection(transport: serverEnd, handler: handler)
        let server = server
        run = Task { try await server.run() }
        client = LanguageServerConnection(transport: recorder)
    }

    func sharedProvider() async throws -> LanguageServiceProvider {
        try await client.start()
        let diagnostics = DiagnosticsStore()
        await diagnostics.observe(client)
        let result = try await client.initialize(InitializeRequest(
            rootURI: nil, capabilities: .swiftLSP, workspaceFolders: nil
        ))
        return LanguageServiceProvider(
            name: "Echo", sharing: client, capabilities: result.capabilities, diagnostics: diagnostics
        )
    }

    func publish(_ message: String, uri: String, version: Int?) async throws {
        let range = Position(line: 0, utf16index: 0)..<Position(line: 0, utf16index: 3)
        try await server.send(PublishDiagnosticsNotification(
            uri: try DocumentURI(string: uri), version: version,
            diagnostics: [Diagnostic(range: range, severity: .error, source: "echo", message: message)]
        ))
    }
}

@MainActor
private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() {
        guard ContinuousClock.now < deadline else { throw CancellationError() }
        try await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor
struct ProvenanceTests {
    private let swift = Language.swift

    private func route(_ provider: LanguageServiceProvider) throws -> LanguageRoute {
        var registry = LanguageServiceRegistry()
        registry.setProvider(provider, for: swift, in: .document)
        return try #require(registry.resolve(.fileExtension("swift")))
    }

    /// Regression: the diagnostics store outlives an opening and Swift-LSP
    /// restarts versions at 1, so a reopened URI could inherit a report.
    @Test func anEarlierOpeningCannotUpdateTheCurrentOne() async throws {
        let harness = Harness()
        let route = try route(try await harness.sharedProvider())
        let uri = "file:///reopen.swift"
        let first = EditorSession(uri: uri, text: "let a = 1")
        try await route.withBinding(to: first) { binding in
            try await harness.publish("first opening", uri: uri, version: nil)
            try await waitUntil { binding.diagnosticReport != nil }
            #expect(binding.diagnosticReport?.source.opening == first.source.opening)
        }
        try await first.close()

        let second = EditorSession(uri: uri, text: "let a = 1")
        try await route.withBinding(to: second) { binding in
            // Opening has already delivered whatever the store held.
            #expect(binding.diagnosticReport == nil)
            #expect(binding.deliveredReports == 0)
            try await harness.publish("second opening", uri: uri, version: 1)
            try await waitUntil { binding.diagnosticReport != nil }
            let report = try #require(binding.diagnosticReport)
            #expect(report.diagnostics.map(\.message) == ["second opening"])
            #expect(report.source.opening == second.source.opening)
            #expect(!report.isVersionConfirmed)
        }
        try await second.close()
        try await harness.client.shutdown()
        _ = try await harness.run.value
    }

    @Test func delayedReportsAcrossAnEditAndUndo() async throws {
        let harness = Harness()
        let route = try route(try await harness.sharedProvider())
        let uri = "file:///undo.swift"
        let session = EditorSession(uri: uri, text: "let a")
        try await route.withBinding(to: session) { binding in
            try await harness.publish("unversioned", uri: uri, version: nil)
            try await waitUntil { binding.deliveredReports >= 1 }
            try #require(binding.deliveredReports == 1)
            let opened = session.source
            #expect(binding.diagnosticReport?.source.revision == 0)

            // Hover flushes each edit, so the server sees versions 2 and 3.
            try session.replace(with: "let b", editedRange: NSRange(location: 4, length: 1))
            #expect(binding.diagnosticReport == nil)
            #expect(await binding.hover(at: 0)?.markdown == "let b")
            try session.replace(with: "let a", editedRange: NSRange(location: 4, length: 1))
            #expect(await binding.hover(at: 0)?.markdown == "let a")
            #expect(binding.diagnosticReport == nil)

            // Version 1 analyzed identical bytes but belongs to an older
            // revision. Swift-LSP drops it. The store keeps only the latest
            // entry per URI, so give the stale one time to be processed
            // before the current version replaces it.
            try await harness.publish("stale", uri: uri, version: 1)
            #expect(await binding.hover(at: 0)?.markdown == "let a")
            try await Task.sleep(for: .milliseconds(200))
            #expect(binding.deliveredReports == 1)
            #expect(binding.diagnosticReport == nil)
            try await harness.publish("current", uri: uri, version: 3)
            try await waitUntil { binding.diagnostics.map(\.message) == ["current"] }
            #expect(binding.diagnosticSource?.revision == 2)

            // Without a version the report is attributed to the bytes the
            // editor has now. It stays provisional and cannot validate the
            // snapshot a host captured before the edit.
            try await harness.publish("absent", uri: uri, version: nil)
            try await waitUntil { binding.diagnostics.map(\.message) == ["absent"] }
            let report = try #require(binding.diagnosticReport)
            #expect(report.diagnostics.map(\.message) == ["absent"])
            #expect(!report.isVersionConfirmed)
            #expect(report.source.revision == 2)
            #expect(!session.isCurrent(opened))

            try session.replace(with: "let c", editedRange: NSRange(location: 4, length: 1))
            #expect(binding.diagnosticReport == nil)
        }
        #expect(session.serviceState == .offline)
        try await harness.client.shutdown()
        _ = try await harness.run.value
    }

    @Test func positionsAreWrittenAsIntegers() async throws {
        let harness = Harness()
        let route = try route(try await harness.sharedProvider())
        var lines = (0..<10).map { "// line \($0)" }
        lines.append("let value = \"" + String(repeating: "x", count: 200) + "\"")
        let text = lines.joined(separator: "\n")
        let session = EditorSession(uri: "file:///wide.swift", text: text)
        let offset = text.utf16.count - text.split(separator: "\n").last!.utf16.count + 200
        try await route.withBinding(to: session) { binding in
            #expect(await binding.hover(at: offset)?.markdown == text)
        }
        let wire = String(decoding: harness.recorder.sent.withLock { $0 }, as: UTF8.self)
        let hover = try #require(wire.range(of: #""method":"textDocument/hover""#)
            ?? wire.range(of: "textDocument/hover"))
        let tail = String(wire[hover.lowerBound...].prefix(400))
        let compact = tail.replacingOccurrences(of: " ", with: "")
        #expect(compact.contains(#""line":10"#))
        #expect(compact.contains(#""character":200"#))
        #expect(!compact.contains("10.0"))
        #expect(!compact.contains("200.0"))
        try await harness.client.shutdown()
        _ = try await harness.run.value
    }

    @Test func cancellingAnOwnedOperationClosesOnceAndAllowsRetry() async throws {
        let session = EditorSession(uri: "file:///cancel.swift", text: "let i = 0")
        for attempt in 0..<2 {
            let harness = Harness()
            let provider = LanguageServiceProvider(name: "Owned") { _ in harness.client }
            let route = try route(provider)
            if attempt == 0 {
                let operation = Task { @MainActor in
                    try await route.withBinding(to: session) { _ in
                        try await Task.sleep(for: .seconds(60))
                    }
                }
                try await waitUntil { session.serviceState == .ready }
                operation.cancel()
                await #expect(throws: CancellationError.self) { try await operation.value }
            } else {
                try await route.withBinding(to: session) { binding in
                    #expect(await binding.hover(at: 0)?.markdown == "let i = 0")
                }
            }
            #expect(session.serviceState == .offline)
            #expect(await harness.client.isClosed)
            #expect(harness.handler.shutdowns.withLock { $0 } == 1)
            #expect(try await harness.run.value)
        }
    }

    @Test func losingOrRemovingAProviderKeepsLexicalEditing() async throws {
        let harness = Harness()
        let provider = LanguageServiceProvider(name: "Fragile") { _ in harness.client }
        var registry = LanguageServiceRegistry()
        registry.setProvider(provider, for: swift, in: .document)
        let connected = try #require(registry.resolve(.fileExtension("swift")))
        let session = EditorSession(uri: "file:///lost.swift", text: "let i = 0")
        let service = DocumentLanguageService(session: session, route: connected)
        let lifetime = Task { await service.run() }
        try await waitUntil { service.status == .connected("Fragile") }
        #expect(await service.binding?.hover(at: 0)?.markdown == "let i = 0")

        // The server process disappears without a shutdown handshake.
        await harness.server.close()
        try await waitUntil { service.status == .unavailable }
        await lifetime.value
        #expect(service.binding == nil)
        #expect(session.serviceState == .offline)
        try session.replace(with: "let i = 1")
        #expect(session.source.revision == 1)

        // Removing the provider affects new openings only. The route still
        // carries the grammar for lexical editing.
        registry.setProvider(nil, for: swift, in: .document)
        let lexical = try #require(registry.resolve(.fileExtension("swift")))
        #expect(lexical.providerName == nil)
        #expect(lexical.syntax == "swift")
        let next = EditorSession(uri: "file:///lost.swift", text: session.source.text)
        let fallback = DocumentLanguageService(session: next, route: lexical)
        await fallback.run()
        #expect(fallback.status == .syntaxOnly)
        try next.replace(with: "let i = 2")
        #expect(next.source.revision == 1)
        try await session.close()
        try await next.close()
    }
}
#endif
