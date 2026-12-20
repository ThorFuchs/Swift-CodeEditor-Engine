// SPDX-License-Identifier: Apache-2.0
import CodeEditorLSP
import Foundation
import LanguageServerProtocol
import SwiftHighlight
import SwiftLSP
import SwiftMathLSP

extension LanguageServiceRegistry {
    /// This sample supplies its own servers. Hosts may add a shared Typst
    /// session or replace these registrations before constructing BlockPage.
    public static func blockPilot(enableSourceKit: Bool = false) -> Self {
        var registry = Self()
        let math = LanguageServiceProvider(name: "Math LSP") { _ in
            try await MathLanguageServer.inProcess().client
        }
        registry.setProvider(math, for: Language(rawValue: "katex"), in: .fence)
        #if os(macOS)
        if enableSourceKit {
            registry.setProvider(.sourceKit(
                executable: URL(fileURLWithPath: "/usr/bin/xcrun"), arguments: ["sourcekit-lsp"]
            ), for: .swift, in: .fence)
        }
        #endif
        return registry
    }
}

#if os(macOS) || os(Linux)
extension LanguageServiceProvider {
    static func sourceKit(executable: URL, arguments: [String]) -> Self {
        Self(name: "SourceKit-LSP") { _ in
            LanguageServerConnection(transport: ProcessTransport(
                executable: executable, arguments: arguments,
                currentDirectory: FileManager.default.temporaryDirectory
            ))
        }
    }
}
#endif

/// Only the host knows when a row has been replaced. Check its generation
/// before publishing results or returning from a suspended native callback.
@MainActor
final class FenceService {
    private let opening: BlockOpening
    private let service: DocumentLanguageService

    init(opening: BlockOpening) {
        self.opening = opening
        self.service = DocumentLanguageService(session: opening.editor, route: opening.fence?.route)
    }

    var binding: LanguageBinding? { opening.isCurrent ? service.binding : nil }
    var diagnostics: [CodeDiagnostic] { binding?.diagnostics ?? [] }
    var highlights: [SemanticHighlight] { binding?.semanticHighlights ?? [] }
    var status: String {
        switch service.status {
        case .syntaxOnly: "Syntax"
        case .connecting: "Connecting…"
        case .connected(let name): name
        case .unavailable: "Language service unavailable"
        }
    }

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
        guard opening.isCurrent else { return }
        await service.run()
    }
}
