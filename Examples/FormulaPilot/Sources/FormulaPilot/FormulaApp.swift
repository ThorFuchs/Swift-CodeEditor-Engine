// SPDX-License-Identifier: Apache-2.0
#if os(macOS)
import CodeEditorDiff
import CodeEditorLSP
import CodeEditorSession
import CodeEditorUI
import LanguageServerProtocol
import SwiftMathLSP
import SwiftHighlight
import SwiftHighlightEditor
import SwiftHighlightSwiftUI
import SwiftUI

struct FormulaApp: App {
    var body: some Scene {
        Window("Formula Pilot", id: "formula") {
            FormulaWindow().frame(minWidth: 540, minHeight: 300)
        }
        .defaultSize(width: 720, height: 420)
    }
}

private struct FormulaWindow: View {
    private static let initial = #"\sqrt[3]{x} + \frac{1}{2}"#
    @State private var text = initial
    @State private var selection: TextSelection?
    @State private var session = EditorSession(uri: "file:///example.katex", text: initial)
    @State private var service: DocumentLanguageService?
    private var binding: LanguageBinding? { service?.binding }
    private var status: String {
        switch service?.status {
        case .connected(let name): name + " · connected"
        case .unavailable: "Language service unavailable"
        case .syntaxOnly: "Syntax"
        case .connecting, nil: "Connecting…"
        }
    }
    @State private var bars = CodeLineDecorations()

    /// Line and UTF-16 column of the caret, from the editor's selection.
    private var cursor: String {
        guard let selection, case .selection(let range) = selection.indices,
              range.lowerBound <= text.endIndex else { return "" }
        let before = text[..<range.lowerBound]
        let line = before.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
        let start = before.lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
        let column = text.utf16.distance(from: start, to: range.lowerBound) + 1
        return "Line \(line), Column \(column)"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("example.katex", systemImage: "function")
                Spacer()
                Button("Select \\frac") {
                    if let range = text.range(of: #"\frac"#) { selection = TextSelection(range: range) }
                }
                Button("Use current text as base") {
                    session.setComparisonBase(session.source.text)
                    bars = CodeLineDecorations()
                }
            }
            .padding()
            Divider()
            SessionEditor(text: $text, selection: $selection, language: "latex", session: session)
                .codeLineNumbers()
                .codeLineDecorations(bars)
                .codeBracketMatching()
                .codeSemanticHighlights(binding?.semanticHighlights ?? [])
                .codeDiagnostics(binding?.diagnostics ?? [])
                .codeCompletions(triggerCharacters: binding?.completionTriggerCharacters ?? []) { value, offset, trigger in
                    guard session.source.text.utf8.elementsEqual(value.utf8) else { return [] }
                    return await binding?.completions(at: offset, trigger: trigger) ?? []
                }
                .codeHover { value, offset in
                    guard session.source.text.utf8.elementsEqual(value.utf8) else { return nil }
                    return await binding?.hover(at: offset)
                }
                .task(id: text) {
                    guard let input = session.comparison() else { return }
                    let result = await Task.detached { ChangeBars(input) }.value
                    if !Task.isCancelled, let current = result.decorations(in: session) {
                        bars = current
                    }
                }
            Divider()
            HStack {
                Text(status)
                Spacer()
                Text(cursor)
                Spacer()
                Text(#"Type \fr or hover over \sqrt"#)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding()
        }
        .task {
            session.setComparisonBase(Self.initial)
            var registry = LanguageServiceRegistry()
            let math = LanguageServiceProvider(name: "Math LSP") { _ in
                try await MathLanguageServer.inProcess().client
            }
            registry.setProvider(math, for: Language(rawValue: "katex"), in: .document)
            let current = service ?? DocumentLanguageService(
                session: session, route: registry.resolve(.fileExtension("katex"))
            )
            service = current
            await current.run()
        }
    }
}
#endif
