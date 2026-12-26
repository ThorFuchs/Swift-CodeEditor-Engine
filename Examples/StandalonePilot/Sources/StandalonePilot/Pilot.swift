// SPDX-License-Identifier: Apache-2.0
import CodeEditorDiff
import CodeEditorLSP
import CodeEditorSession
import Foundation
import LanguageServerProtocol
import SwiftHighlight
import SwiftLSP
import SwiftMathLSP
import Synchronization

/// Holds the first didOpen until the host releases it, so edits can arrive
/// while the language service is still starting.
final class GatedTransport: LSPTransport {
    private let inner: InMemoryTransport
    private let armed: Mutex<Bool>
    let held = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()

    init(_ inner: InMemoryTransport, gated: Bool) {
        self.inner = inner
        armed = Mutex(gated)
    }

    func open() async throws -> AsyncThrowingStream<Data, any Error> { try await inner.open() }

    func send(_ data: Data) async throws {
        let hold = armed.withLock { armed in
            guard armed, String(decoding: data, as: UTF8.self).contains("textDocument/didOpen") else { return false }
            armed = false
            return true
        }
        if hold {
            held.continuation.yield()
            for await _ in release.stream { break }
        }
        try await inner.send(data)
    }

    func close() async { await inner.close() }
}

/// The host side: file access, server process and registry stay here.
@MainActor
final class Host {
    let file: URL
    private(set) var transport: GatedTransport?

    init() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("StandalonePilot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("notes.katex")
        try Data(#"\sqrt{x}"#.utf8).write(to: file)
    }

    func read() throws -> String { String(decoding: try Data(contentsOf: file), as: UTF8.self) }
    func save(_ text: String) throws { try Data(text.utf8).write(to: file, options: .atomic) }
    func remove() { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

    /// A fresh in-process math server per opening. The first one holds didOpen.
    func registry(gated: Bool, available: Bool = true) -> LanguageServiceRegistry {
        let provider = LanguageServiceProvider(name: "Math LSP") { [weak self] _ in
            struct MissingServer: Error {}
            guard available else { throw MissingServer() }
            let (clientEnd, serverEnd) = InMemoryTransport.pair()
            let server = LanguageClientConnection(transport: serverEnd, handler: MathLanguageServer())
            try await server.start()
            Task { await server.waitUntilClosed() }
            let transport = GatedTransport(clientEnd, gated: gated)
            self?.transport = transport
            return LanguageServerConnection(transport: transport)
        }
        var registry = LanguageServiceRegistry()
        registry.setProvider(provider, for: Language(rawValue: "katex"), in: .document)
        return registry
    }
}

struct Failure: Error, CustomStringConvertible {
    let description: String
}

@MainActor
func check(_ condition: Bool, _ label: String) throws {
    guard condition else { throw Failure(description: "FAILED: " + label) }
    print("✓ " + label)
}

@MainActor
func wait(_ label: String, until condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() {
        guard ContinuousClock.now < deadline else { throw Failure(description: "TIMEOUT: " + label) }
        try await Task.sleep(for: .milliseconds(5))
    }
}

@main
enum Pilot {
    @MainActor
    static func main() async throws {
        do {
            let lines = Int(CommandLine.arguments.last ?? "") ?? 20_000
            if CommandLine.arguments.contains("--measure-editor") {
                #if os(macOS)
                try await EditorMeasurement.run(lines: lines)
                #else
                throw Failure(description: "--measure-editor needs macOS")
                #endif
            } else if CommandLine.arguments.contains("--measure") {
                try await Measurement.run(lines: lines)
            } else {
                try await Acceptance.run()
            }
        } catch {
            print(error)
            exit(1)
        }
    }
}
