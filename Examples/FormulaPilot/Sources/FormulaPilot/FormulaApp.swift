// SPDX-License-Identifier: Apache-2.0
#if os(macOS)
import CodeEditorDiff
import CodeEditorLSP
import CodeEditorSession
import CodeEditorUI
import LanguageServerProtocol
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
    @State private var session = EditorSession(uri: "file:///example.katex", text: initial)
    @State private var binding: LanguageBinding?
    @State private var status = "Connecting…"
    @State private var bars = CodeLineDecorations()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("example.katex", systemImage: "function")
                Spacer()
                Button("Use current text as base") {
                    session.setComparisonBase(session.source.text)
                    bars = CodeLineDecorations()
                }
            }
            .padding()
            Divider()
            SessionEditor(text: $text, language: "latex", session: session)
                .codeLineNumbers()
                .codeLineDecorations(bars)
                .codeBracketMatching()
                .codeCompletions(triggerCharacters: ["\\", "{"]) { value, offset, trigger in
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
                Text(#"Type \fr or hover over \sqrt"#)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding()
        }
        .task {
            session.setComparisonBase(Self.initial)
            do {
                let server = try await FormulaServer()
                do {
                    binding = try await server.attach(session, language: Language(rawValue: "katex"))
                    status = "Math language server · connected"
                    // Keep the host alive for this view's lifetime.
                    let lifetime = AsyncStream<Void>.makeStream()
                    for await _ in lifetime.stream {}
                    lifetime.continuation.finish()
                } catch {
                    status = "Language service unavailable"
                }
                binding = nil
                try? await session.stop()
                try? await server.shutdown()
            } catch {
                status = "Language service unavailable"
            }
        }
    }
}
#endif
