// SPDX-License-Identifier: Apache-2.0
#if LSP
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
        ), store: diagnostics)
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

    /// The latest report while its source is still the session's current
    /// source. Nil means pending, offline or superseded, which is distinct
    /// from a server reporting no problems.
    public var diagnosticReport: DiagnosticReport? {
        guard let report = service.feedback.report, session.isCurrent(report.source) else { return nil }
        return report
    }

    /// SwiftUI observes these values through the binding.
    public var diagnostics: [CodeDiagnostic] { diagnosticReport?.diagnostics ?? [] }
    public var diagnosticSource: SourceSnapshot? { diagnosticReport?.source }
    public var semanticHighlights: [SemanticHighlight] { service.feedback.highlights }
    var deliveredReports: Int { service.feedback.deliveries }
    public var completionTriggerCharacters: Set<Character> { service.client.completionTriggerCharacters }

    /// Pass the view that asks when several views show this session.
    public func hover(at offset: Int, in view: EditorView? = nil) async -> CodeHover? {
        guard service.client.isOpen, let ticket = begin(.hover, at: offset, in: view) else { return nil }
        let result = await service.client.hover(text: ticket.source.text, offset: offset)
        return !Task.isCancelled && session.accepts(ticket) ? result : nil
    }

    /// For a native menu that filters and applies rows itself. The rows are
    /// valid for the request's text only. Swift Highlight's controller must
    /// recheck them before it applies one; see `completionOffer` otherwise.
    public func completions(
        at offset: Int, trigger: CodeCompletionTrigger, in view: EditorView? = nil
    ) async -> [CodeCompletion] {
        await completionOffer(at: offset, trigger: trigger, in: view)?.candidates ?? []
    }

    /// Use this API when acceptance happens later, for example in a menu.
    /// The offer is checked once when the server answers and again when an
    /// entry is accepted.
    public func completionOffer(
        at offset: Int, trigger: CodeCompletionTrigger, in view: EditorView? = nil
    ) async -> CompletionOffer? {
        guard service.client.isOpen, let ticket = begin(.completion, at: offset, in: view) else { return nil }
        let result = await service.client.completions(text: ticket.source.text, insertionPoint: offset, trigger: trigger)
        guard !Task.isCancelled, session.accepts(ticket) else { return nil }
        return CompletionOffer(candidates: result, request: ticket)
    }

    public func definitions(at offset: Int, in view: EditorView? = nil) async -> [DocumentLocation] {
        guard service.client.isOpen, let ticket = begin(.definition, at: offset, in: view) else { return [] }
        let result = await service.client.definitions(text: ticket.source.text, offset: offset)
        return !Task.isCancelled && session.accepts(ticket) ? result : []
    }

    private func begin(_ kind: RequestKind, at offset: Int, in view: EditorView?) -> LanguageRequest? {
        guard let view else { return session.begin(kind, at: offset) }
        guard view.session === session else { return nil }
        return view.begin(kind, at: offset)
    }

    @MainActor @Observable
    fileprivate final class Feedback {
        var highlights: [SemanticHighlight] = []
        var report: DiagnosticReport?
        /// Counts accepted reports for deterministic tests.
        @ObservationIgnored var deliveries = 0

        func clear() {
            highlights = []
            report = nil
        }
    }

    /// The Swift-LSP client handles batching, protocol versions and range
    /// translation. The adapter only owns the lifetime of visible results.
    @MainActor
    private final class Service: DocumentService {
        let client: EditorDocumentClient
        let feedback = Feedback()
        private let store: DiagnosticsStore
        private var source: SourceSnapshot?

        init(client: EditorDocumentClient, store: DiagnosticsStore) {
            self.client = client
            self.store = store
            client.currentText = { [weak self] in self?.source?.text }
            client.onDiagnostics = { [weak self] diagnostics in
                guard let self, let source else { return }
                // EditorDocumentClient drops a report whose version differs
                // from the synchronized text, but its callback does not say
                // whether the server sent a version at all.
                feedback.report = DiagnosticReport(
                    diagnostics: diagnostics, source: source, isVersionConfirmed: false
                )
                feedback.deliveries += 1
            }
            client.onSemanticHighlights = { [weak self] highlights in
                guard let self, source != nil else { return }
                feedback.highlights = highlights
            }
        }

        func open(_ source: SourceSnapshot) async throws {
            // The store outlives openings, and Swift-LSP restarts document
            // versions at 1. An entry for an earlier opening of this URI must
            // not be replayed into this one.
            await store.remove(client.uri)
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
            do { try await client.close() } catch {
                await store.remove(client.uri)
                throw error
            }
            await store.remove(client.uri)
        }
    }
}

/// Diagnostics as Swift-LSP delivered them for one local source.
///
/// Swift-LSP 0.5.1 delivers a report only while the editor still has the
/// synchronized text, and drops a report whose server version differs from
/// it. A report without a server version cannot prove which bytes the server
/// analyzed, and the delivery callback does not say whether a version was
/// present. Treat every report as provisional until `isVersionConfirmed`
/// is true. Show it, but never derive an edit or fix from it without a new,
/// revision-checked request.
public struct DiagnosticReport: Sendable {
    public let diagnostics: [CodeDiagnostic]
    /// The session source that was current when the report arrived.
    public let source: SourceSnapshot
    /// True only when the server named the analyzed version and it matched
    /// `source`. Requires an upstream callback that carries the version.
    public let isVersionConfirmed: Bool
}
#endif
