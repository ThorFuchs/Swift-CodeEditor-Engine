// SPDX-License-Identifier: Apache-2.0
import CodeEditorDiff
import CodeEditorLSP
import CodeEditorSession
import Foundation
import LanguageServerProtocol
import SwiftHighlight
import SwiftLSP
import SwiftMathLSP

@MainActor
final class FormulaServer {
    private let client: LanguageServerConnection
    private let diagnostics = DiagnosticsStore()
    private let capabilities: ServerCapabilities

    init() async throws {
        let pair = try await MathLanguageServer.inProcess()
        client = pair.client
        await diagnostics.observe(pair.client)
        do {
            let result = try await pair.client.initialize(InitializeRequest(
                rootURI: nil, capabilities: .swiftLSP, workspaceFolders: nil
            ))
            capabilities = result.capabilities
        } catch {
            await pair.client.close()
            throw error
        }
    }

    var registry: LanguageServiceRegistry {
        var registry = LanguageServiceRegistry()
        let math = LanguageServiceProvider(
            name: "Math LSP", sharing: client, capabilities: capabilities, diagnostics: diagnostics
        )
        registry.setProvider(math, for: Language(rawValue: "katex"), in: .document)
        registry.setProvider(math, for: .markdown, in: .document)
        return registry
    }

    func shutdown() async throws { try await client.shutdown() }
}

@main
enum Pilot {
    enum Failure: Error { case route, hover, completion, outsideFormula, changeBars, staleDiff }

    @MainActor
    static func main() async throws {
        #if os(macOS)
        if CommandLine.arguments.contains("--editor") {
            FormulaApp.main()
            return
        }
        #endif
        let server = try await FormulaServer()
        let formula = EditorSession(uri: "file:///formula.katex", text: #"\sqrt[3]{x}"#)
        let article = EditorSession(uri: "file:///article.md", text: #"Area $x$"#)
        let registry = server.registry
        do {
            guard let math = registry.resolve(.fileExtension("katex")),
                  let prose = registry.resolve(.fileExtension("md")) else { throw Failure.route }
            try await math.withBinding(to: formula) { tex in
                try await prose.withBinding(to: article) { markdown in
                    try await verifyArticle(article, markdown)
                }
                // Closing Markdown must leave the standalone formula connected.
                guard await tex.hover(at: 2)?.markdown.contains(#"\sqrt"#) == true else {
                    throw Failure.hover
                }
                print(#"formula.katex | \sqrt hover after closing article.md | one server, two documents"#)
            }
        } catch {
            try? await server.shutdown()
            throw error
        }
        try await article.close()
        try await formula.close()
        try await server.shutdown()
    }

    @MainActor
    static func verifyArticle(_ article: EditorSession, _ markdown: LanguageBinding) async throws {
        article.setComparisonBase(article.source.text)
        try article.replace(with: #"Area $\fr$"#, editedRange: NSRange(location: 6, length: 3))

        // Request immediately. No sleeps, polling, file access or subprocesses.
        let candidates = await markdown.completions(at: 9, trigger: .invoked)
        guard let fraction = candidates.first(where: { $0.label == #"\frac"# }),
              fraction.range == NSRange(location: 6, length: 3) else { throw Failure.completion }
        guard await markdown.completions(at: 2, trigger: .invoked).isEmpty else {
            throw Failure.outsideFormula
        }
        guard let input = article.comparison() else { throw Failure.changeBars }
        let bars = ChangeBars(input)
        guard bars.decorations(in: article)?.diffMarkers[1] == .changed else { throw Failure.changeBars }
        article.setComparisonBase(article.source.text)
        guard bars.decorations(in: article) == nil else { throw Failure.staleDiff }
        print("article.md revision \(input.source.revision) | \(fraction.label) at UTF-16 6..<9 | outside math: none")
        print("line 1 modified | late result discarded after rebase")
    }
}
