// SPDX-License-Identifier: Apache-2.0
import CodeEditorSession
import LanguageServerProtocol
import SwiftHighlight
import SwiftLSP
import SwiftLSPEditor

/// Binds one session to an initialized connection. The host chooses the
/// server and owns initialization, shared diagnostics and shutdown.
@MainActor
public final class LanguageBinding {
    private let session: EditorSession
    private let service: Service

    private init(session: EditorSession, service: Service) {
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
        let service = Service { source in
            EditorLanguageModel(uri: uri, language: language, text: source.text,
                                connection: connection, capabilities: capabilities,
                                diagnostics: diagnostics)
        }
        try await session.start(service)
        return LanguageBinding(session: session, service: service)
    }

    public func hover(at offset: Int) async -> CodeHover? {
        guard let model = service.model, let ticket = session.begin(.hover, at: offset) else { return nil }
        let result = await model.hover(text: ticket.source.text, offset: offset)
        return !Task.isCancelled && session.accepts(ticket) ? result : nil
    }

    public func completions(at offset: Int, trigger: CodeCompletionTrigger) async -> [CodeCompletion] {
        await completionOffer(at: offset, trigger: trigger)?.candidates ?? []
    }

    /// Use this API when acceptance happens later, for example in a menu.
    public func completionOffer(at offset: Int, trigger: CodeCompletionTrigger) async -> CompletionOffer? {
        guard let model = service.model, let ticket = session.begin(.completion, at: offset) else { return nil }
        let result = await model.completions(text: ticket.source.text, insertionPoint: offset, trigger: trigger)
        guard !Task.isCancelled, session.accepts(ticket) else { return nil }
        return CompletionOffer(candidates: result, request: ticket)
    }

    public func definitions(at offset: Int) async -> [DocumentLocation] {
        guard let model = service.model, let ticket = session.begin(.definition, at: offset) else { return [] }
        let result = await model.definitions(text: ticket.source.text, offset: offset)
        return !Task.isCancelled && session.accepts(ticket) ? result : []
    }

    @MainActor
    private final class Service: DocumentService {
        private let makeModel: (SourceSnapshot) -> EditorLanguageModel
        private(set) var model: EditorLanguageModel?

        init(makeModel: @escaping (SourceSnapshot) -> EditorLanguageModel) {
            self.makeModel = makeModel
        }

        func open(_ source: SourceSnapshot) async throws {
            let model = makeModel(source)
            self.model = model
            try await model.start()
        }

        func enqueue(_ edit: SourceEdit) {
            model?.edit(editedRange: edit.editedRange, changeInLength: edit.changeInLength,
                        text: edit.snapshot.text)
        }

        func close() async throws {
            let closing = model
            model = nil
            try await closing?.stop()
        }
    }
}
