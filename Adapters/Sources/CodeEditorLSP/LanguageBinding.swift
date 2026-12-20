// SPDX-License-Identifier: Apache-2.0
import CodeEditorSession
import LanguageServerProtocol
import Observation
import SwiftHighlight
import SwiftLSP
import SwiftLSPEditor

/// Binds one session to an initialized connection. The host chooses the
/// server and owns initialization, shared diagnostics and shutdown.
@MainActor
public final class LanguageBinding {
    private let session: EditorSession
    private let service: Service
    private let connection: LanguageServerConnection

    private init(session: EditorSession, service: Service, connection: LanguageServerConnection) {
        self.connection = connection
        self.session = session
        self.service = service
    }

    /// Keep a distinct binding for every open URI. A stopped binding cannot
    /// be reused to issue requests against a later attachment.
    public static func attach(
        to session: EditorSession, language: Language,
        connection: LanguageServerConnection, capabilities: ServerCapabilities,
        diagnostics: DiagnosticsStore
    ) async throws -> LanguageBinding {
        let uri = try DocumentURI(string: session.source.uri)
        let service = Service(client: EditorDocumentClient(
            uri: uri, language: language,
            connection: connection, capabilities: capabilities, diagnostics: diagnostics
        ))
        try await session.start(service)
        return LanguageBinding(session: session, service: service, connection: connection)
    }

    func waitForDisconnect() async {
        for await _ in await connection.notifications() {}
    }

    func detach() async {
        // The host may have stopped this binding and attached a successor
        // while the operation was suspended.
        if service.client.isOpen { try? await session.stop() }
    }

    /// SwiftUI observes these values through the binding. A nil snapshot
    /// distinguishes a pending result from a server reporting no problems.
    public var diagnostics: [CodeDiagnostic] { service.feedback.diagnostics }
    public var diagnosticSource: SourceSnapshot? { service.feedback.diagnosticSource }
    public var semanticHighlights: [SemanticHighlight] { service.feedback.highlights }
    public var completionTriggerCharacters: Set<Character> { service.client.completionTriggerCharacters }

    public func hover(at offset: Int) async -> CodeHover? {
        guard service.client.isOpen, let ticket = session.begin(.hover, at: offset) else { return nil }
        let result = await service.client.hover(text: ticket.source.text, offset: offset)
        return !Task.isCancelled && session.accepts(ticket) ? result : nil
    }

    public func completions(at offset: Int, trigger: CodeCompletionTrigger) async -> [CodeCompletion] {
        await completionOffer(at: offset, trigger: trigger)?.candidates ?? []
    }

    /// Use this API when acceptance happens later, for example in a menu.
    public func completionOffer(at offset: Int, trigger: CodeCompletionTrigger) async -> CompletionOffer? {
        guard service.client.isOpen, let ticket = session.begin(.completion, at: offset) else { return nil }
        let result = await service.client.completions(text: ticket.source.text, insertionPoint: offset, trigger: trigger)
        guard !Task.isCancelled, session.accepts(ticket) else { return nil }
        return CompletionOffer(candidates: result, request: ticket)
    }

    public func definitions(at offset: Int) async -> [DocumentLocation] {
        guard service.client.isOpen, let ticket = session.begin(.definition, at: offset) else { return [] }
        let result = await service.client.definitions(text: ticket.source.text, offset: offset)
        return !Task.isCancelled && session.accepts(ticket) ? result : []
    }

    @MainActor @Observable
    fileprivate final class Feedback {
        var highlights: [SemanticHighlight] = []
        var diagnostics: [CodeDiagnostic] = []
        var diagnosticSource: SourceSnapshot?

        func clear() {
            highlights = []
            diagnostics = []
            diagnosticSource = nil
        }
    }

    /// The Swift-LSP client handles batching, protocol versions and range
    /// translation. The adapter only owns the lifetime of visible results.
    @MainActor
    private final class Service: DocumentService {
        let client: EditorDocumentClient
        let feedback = Feedback()
        private var source: SourceSnapshot?

        init(client: EditorDocumentClient) {
            self.client = client
            client.currentText = { [weak self] in self?.source?.text }
            client.onDiagnostics = { [weak self] diagnostics in
                guard let self, let source else { return }
                feedback.diagnostics = diagnostics
                feedback.diagnosticSource = source
            }
            client.onSemanticHighlights = { [weak self] highlights in
                guard let self, source != nil else { return }
                feedback.highlights = highlights
            }
        }

        func open(_ source: SourceSnapshot) async throws {
            self.source = source
            try await client.open(text: source.text)
        }

        func enqueue(_ edit: SourceEdit) {
            source = edit.snapshot
            feedback.clear()
            client.edit(editedRange: edit.editedRange, changeInLength: edit.changeInLength,
                        text: edit.snapshot.text)
        }

        func close() async throws {
            source = nil
            feedback.clear()
            try await client.close()
        }
    }
}
