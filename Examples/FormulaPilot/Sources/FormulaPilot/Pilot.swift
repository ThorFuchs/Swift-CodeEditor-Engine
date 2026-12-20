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

    func attach(_ session: EditorSession, language: Language) async throws -> LanguageBinding {
        try await LanguageBinding.attach(
            to: session, language: language, connection: client,
            capabilities: capabilities, diagnostics: diagnostics
        )
    }

    func shutdown() async throws { try await client.shutdown() }
}

@main
enum Pilot {
    enum Failure: Error { case hover, completion, outsideFormula, changeBars, staleDiff }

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
        let tex = try await server.attach(formula, language: Language(rawValue: "katex"))
        let markdown = try await server.attach(article, language: .markdown)
        article.setComparisonBase(article.source.text)
        try article.replace(with: #"Area $\fr$"#, editedRange: NSRange(location: 6, length: 3))

        // Request immediately. No sleeps, polling, file access or subprocesses.
        let candidates = await markdown.completions(at: 9, trigger: .invoked)
        guard let fraction = candidates.first(where: { $0.label == #"\frac"# }),
              fraction.range == NSRange(location: 6, length: 3) else { throw Failure.completion }
        guard await markdown.completions(at: 2, trigger: .invoked).isEmpty else {
            throw Failure.outsideFormula
        }
        guard let hover = await tex.hover(at: 2), hover.markdown.contains(#"\sqrt"#) else {
            throw Failure.hover
        }
        guard let input = article.comparison() else { throw Failure.changeBars }
        let bars = ChangeBars(input)
        guard bars.decorations(in: article)?.diffMarkers[1] == .changed else { throw Failure.changeBars }
        article.setComparisonBase(article.source.text)
        guard bars.decorations(in: article) == nil else { throw Failure.staleDiff }
        print("article.md revision \(input.source.revision) | \(fraction.label) at UTF-16 6..<9 | outside math: none")
        print(#"formula.katex | \sqrt hover confirmed | one server, two documents"#)
        print("line 1 modified | late result discarded after rebase")
        try await article.close()
        try await formula.close()
        try await server.shutdown()
    }
}
