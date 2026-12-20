// SPDX-License-Identifier: Apache-2.0
import CodeEditorLSP
import CodeEditorSession
import Foundation
import LanguageServerProtocol
import Observation
import SwiftHighlight
import SwiftLSP
import SwiftMathLSP

/// The host chooses the executable, never the fence or its metadata.
enum FenceServer {
    case math
    #if os(macOS) || os(Linux)
    case sourceKit(executable: URL, arguments: [String])
    #endif

    func connect() async throws -> LanguageServerConnection {
        switch self {
        case .math:
            return try await MathLanguageServer.inProcess().client
        #if os(macOS) || os(Linux)
        case .sourceKit(let executable, let arguments):
            let client = LanguageServerConnection(transport: ProcessTransport(
                executable: executable, arguments: arguments,
                currentDirectory: FileManager.default.temporaryDirectory
            ))
            do {
                try await client.start()
                return client
            } catch {
                await client.close()
                throw error
            }
        #endif
        }
    }
}

/// A visible row leases one server. Lazy disappearance stops the connection
/// without retiring an opening that is still the active draft.
@MainActor @Observable
final class FenceService {
    private let opening: BlockOpening
    private let server: FenceServer?
    private(set) var binding: LanguageBinding?
    private(set) var status = "Syntax"
    @ObservationIgnored private var lifetime: Task<Void, Never>?

    init(opening: BlockOpening, sourceKit: FenceServer? = nil) {
        self.opening = opening
        switch opening.fence?.language {
        case "katex": server = .math
        case "swift": server = sourceKit
        default: server = nil
        }
    }

    var diagnostics: [CodeDiagnostic] { opening.isCurrent ? binding?.diagnostics ?? [] : [] }
    var highlights: [SemanticHighlight] { opening.isCurrent ? binding?.semanticHighlights ?? [] : [] }

    func hover(_ text: String, at offset: Int) async -> CodeHover? {
        guard opening.isCurrent, text.utf8.elementsEqual(opening.editor.source.text.utf8) else { return nil }
        let value = await binding?.hover(at: offset)
        return opening.isCurrent ? value : nil
    }

    func completions(_ text: String, at offset: Int, trigger: CodeCompletionTrigger) async -> [CodeCompletion] {
        guard opening.isCurrent, text.utf8.elementsEqual(opening.editor.source.text.utf8) else { return [] }
        let result = await binding?.completions(at: offset, trigger: trigger) ?? []
        return opening.isCurrent ? result : []
    }

    func run() async {
        guard let server, let language = opening.fence?.language else { return }
        let previous = lifetime
        previous?.cancel()
        let task = Task {
            await previous?.value
            guard !Task.isCancelled, opening.isCurrent else { return }
            await serve(server, language: language)
        }
        lifetime = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: { task.cancel() }
    }

    private func serve(_ server: FenceServer, language: String) async {
        status = "Connecting…"
        var connection: LanguageServerConnection?
        let editor = opening.editor
        var attached = false
        do {
            let client = try await server.connect()
            connection = client
            try Task.checkCancellation()
            let diagnostics = DiagnosticsStore()
            await diagnostics.observe(client)
            let initialized = try await client.initialize(InitializeRequest(
                rootURI: nil, capabilities: .swiftLSP, workspaceFolders: nil
            ))
            let next = try await LanguageBinding.attach(
                to: editor, language: Language(rawValue: language), connection: client,
                capabilities: initialized.capabilities, diagnostics: diagnostics
            )
            attached = true
            try Task.checkCancellation()
            if opening.isCurrent {
                binding = next
                status = language == "swift" ? "SourceKit-LSP" : "Math LSP"
                // This stream ends both on view cancellation and when the
                // transport closes unexpectedly. Drop stale feedback in both cases.
                for await _ in await client.notifications() {}
                if !Task.isCancelled { status = "Language service unavailable" }
            }
        } catch {
            if !Task.isCancelled { status = "Language service unavailable" }
        }
        binding = nil
        if Task.isCancelled { status = "Syntax" }
        // Complete teardown outside the cancelled view task. A subsequent
        // appearance must not race didClose on this editor.
        await Task { @MainActor in
            if attached { try? await editor.stop() }
            if let connection {
                if attached {
                    do { try await connection.shutdown() }
                    catch { await connection.close() }
                } else {
                    await connection.close()
                }
            }
        }.value
    }
}
