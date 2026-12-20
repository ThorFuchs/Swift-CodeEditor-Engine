// SPDX-License-Identifier: Apache-2.0
#if LSP
import CodeEditorSession
import Foundation
import LanguageServerProtocol
import SwiftHighlight
import SwiftLSP

/// A host's explicit registrations. Looking up a language never starts a
/// server. Copy the registry to specialize a window or a workspace.
@MainActor
public struct LanguageServiceRegistry {
    public enum Scope: Hashable { case document, fence }

    public enum Input {
        /// A host-detected language name or a Swift Highlight alias.
        case language(String)
        /// A path extension without the dot. File discovery stays with the host.
        case fileExtension(String)
        /// One parser-approved info word, with no attributes or arguments.
        case fence(String)
    }

    private var providers: [Scope: [String: LanguageServiceProvider]] = [:]

    public init() {}

    /// Replaces the provider for this exact LSP language and scope.
    /// Pass nil to disable it for future openings.
    public mutating func setProvider(
        _ provider: LanguageServiceProvider?, for language: Language, in scope: Scope
    ) {
        providers[scope, default: [:]][language.rawValue] = provider
    }

    /// Keep the grammar, wire identifier and virtual file suffix distinct.
    /// An unknown input returns nil. A known language without a provider
    /// still has a route for lexical editing.
    public func resolve(_ input: Input) -> LanguageRoute? {
        let scope: Scope
        let name: String
        switch input {
        case .language(let value):
            scope = .document
            name = value.lowercased()
        case .fileExtension(let value):
            scope = .document
            switch value.lowercased() {
            case "m": name = "objectivec"
            case "md": name = "markdown"
            case "typ": name = "typst"
            default: name = value.lowercased()
            }
        case .fence(let value):
            scope = .fence
            name = value.lowercased()
        }
        guard !name.isEmpty, name.utf8.count <= 64,
              name.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0)
                  || [45, 43, 35, 95, 46].contains($0) }) else { return nil }

        let syntax: String
        let language: Language
        let suffix: String
        if name == "katex" || (scope == .fence && (name == "math" || name == "tex-math")) {
            syntax = "latex"
            language = Language(rawValue: "katex")
            suffix = "katex"
        } else {
            guard let canonical = Highlighter.shared.canonicalLanguageName(for: name) else { return nil }
            syntax = canonical
            switch canonical {
            case "typst": language = Language(rawValue: "typst"); suffix = "typ"
            case "markdown": language = .markdown; suffix = "md"
            case "objectivec": language = .objective_c; suffix = "m"
            default: language = Language(rawValue: canonical); suffix = canonical
            }
        }
        return LanguageRoute(
            syntax: syntax, language: language, fileExtension: suffix,
            provider: providers[scope]?[language.rawValue]
        )
    }
}

/// A resolved opening keeps its provider even if the host later changes
/// the registry for other editors.
@MainActor
public struct LanguageRoute {
    public let syntax: String
    public let language: Language
    public let fileExtension: String
    public var providerName: String? { provider?.name }
    fileprivate let provider: LanguageServiceProvider?

    public enum Failure: Error { case noProvider }

    /// Scope a command-line or headless operation to one document. The
    /// binding is retired on return, cancellation or error.
    public func withBinding(
        to session: EditorSession,
        perform: @MainActor (LanguageBinding) async throws -> Void
    ) async throws {
        guard let provider else { throw Failure.noProvider }
        try Task.checkCancellation()
        guard !session.isClosed else { throw EditorSession.Failure.closed }
        guard session.serviceState == .offline else { throw EditorSession.Failure.serviceBusy }
        let uri = try DocumentURI(string: session.source.uri)
        let endpoint = try await provider.open(uri)
        var binding: LanguageBinding?
        do {
            try Task.checkCancellation()
            let active = try await LanguageBinding.attach(
                to: session, language: language, connection: endpoint.client,
                capabilities: endpoint.capabilities, diagnostics: endpoint.diagnostics
            )
            binding = active
            try Task.checkCancellation()
            try await perform(active)
        } catch {
            await endpoint.finish(binding)
            throw error
        }
        await endpoint.finish(binding)
    }
}

/// Transport choice, executable paths, workspace roots and access policy
/// are always supplied by the host. A document can also borrow a live server.
@MainActor
public struct LanguageServiceProvider {
    public let name: String
    fileprivate let open: @MainActor (DocumentURI) async throws -> Endpoint

    /// A fresh connection per opening. The adapter starts the transport if
    /// needed, performs the LSP handshake and shuts it down after didClose.
    public init(
        name: String,
        request: InitializeRequest = InitializeRequest(
            rootURI: nil, capabilities: .swiftLSP, workspaceFolders: nil
        ),
        connect: @escaping @MainActor (DocumentURI) async throws -> LanguageServerConnection
    ) {
        self.name = name
        open = { uri in
            let client = try await connect(uri)
            do {
                try Task.checkCancellation()
                try await client.start()
                let diagnostics = DiagnosticsStore()
                await diagnostics.observe(client)
                let result = try await client.initialize(request)
                return Endpoint(client: client, capabilities: result.capabilities,
                                diagnostics: diagnostics, owned: true)
            } catch {
                await client.close()
                throw error
            }
        }
    }

    /// Use the host's initialized client and diagnostics observer. The host
    /// keeps the connection alive and coordinates unique open URIs.
    public init(
        name: String, sharing client: LanguageServerConnection,
        capabilities: ServerCapabilities, diagnostics: DiagnosticsStore
    ) {
        self.name = name
        open = { _ in
            Endpoint(client: client, capabilities: capabilities, diagnostics: diagnostics, owned: false)
        }
    }

    @MainActor
    fileprivate struct Endpoint {
        let client: LanguageServerConnection
        let capabilities: ServerCapabilities
        let diagnostics: DiagnosticsStore
        let owned: Bool

        func finish(_ binding: LanguageBinding?) async {
            // Cancellation of a SwiftUI task must not cancel shutdown.
            await Task { @MainActor in
                await binding?.detach()
                guard owned else { return }
                do { try await client.shutdown() }
                catch { await client.close() }
            }.value
        }
    }
}
#endif
