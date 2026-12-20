// SPDX-License-Identifier: Apache-2.0
#if os(macOS) || os(iOS)
import CodeEditorSession
import CodeEditorLSP
import Foundation
import CodeEditorUI
import SwiftHighlightEditor
import SwiftHighlightSwiftUI
import SwiftUI
import SwiftUIMDEditor

/// One native editor inside the upstream block view. The surrounding
/// Markdown rows use the model's prepared document and remain rendered.
public struct BlockPage: View {
    private let document: BlockDocument

    private let registry: LanguageServiceRegistry

    public init(document: BlockDocument, enableSourceKit: Bool = false) {
        self.init(document: document, registry: .blockPilot(enableSourceKit: enableSourceKit))
    }

    public init(document: BlockDocument, registry: LanguageServiceRegistry) {
        self.document = document
        self.registry = registry
    }

    public var body: some View {
        let model = document.model
        MarkdownBlockEditor(model, editor: { input in
            if let request = input.caret {
                ActiveRow(input: input, model: model, request: request, registry: registry)
                    .id(request)
            }
        }, placeholder: { input in
            MarkdownRenderedBlock(input, document: model.document)
        })
    }
}

// SwiftUI evaluates the StateObject initializer once for this row opening.
// Rebuilding the view must not reissue focus or rescan a long block.
@MainActor
private final class NativeInput: ObservableObject {
    let opening: BlockOpening
    let focus: CodeEditorFocusRequest
    let service: FenceService

    init(model: MarkdownBlockEditorModel, request: BlockCaretRequest, registry: LanguageServiceRegistry) {
        let opening = BlockOpening(model: model, request: request, registry: registry)
        self.opening = opening
        self.service = FenceService(opening: opening)
        self.focus = CodeEditorFocusRequest(insertionPoint: opening.offset)
    }
}

private struct ActiveRow: View {
    let input: MarkdownBlockEditorInput
    @StateObject private var state: NativeInput

    init(input: MarkdownBlockEditorInput, model: MarkdownBlockEditorModel, request: BlockCaretRequest, registry: LanguageServiceRegistry) {
        self.input = input
        _state = StateObject(wrappedValue: NativeInput(model: model, request: request, registry: registry))
    }

    var body: some View {
        let opening = state.opening
        let text = Binding(get: { opening.text }, set: { opening.text = $0 })
        let service = state.service
        let editor = SessionEditor(text: text, language: opening.fence?.syntax ?? "markdown", session: opening.editor)
            .codeLineNumbers(opening.fence != nil)
            .codeLineWrapping(true)
            .codeEditorSizing(.fitsContent)
            .codeEditorFocus(state.focus)
            .codeEditorBoundary { boundary in
                guard opening.isCurrent else { return false }
                switch boundary {
                case .top(let column): return input.crossEdge(.top, column)
                case .bottom(let column): return input.crossEdge(.bottom, column)
                case .escape, .commandReturn: return input.leave()
                }
            }
        Group {
            if let fence = opening.fence {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(fence.language, systemImage: "chevron.left.forwardslash.chevron.right")
                            .fontWeight(.semibold)
                        Spacer()
                        if !service.diagnostics.isEmpty {
                            Label(String(service.diagnostics.count), systemImage: "exclamationmark.triangle")
                        }
                        Text(service.status)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    editor
                        .codeSemanticHighlights(service.highlights)
                        .codeDiagnostics(service.diagnostics)
                        .codeCompletions(triggerCharacters: service.binding?.completionTriggerCharacters ?? []) {
                            value, offset, trigger in
                            await service.completions(value, at: offset, trigger: trigger)
                        }
                        .codeHover { value, offset in await service.hover(value, at: offset) }
                }
                .task { await service.run() }
            } else {
                editor
            }
        }
        .onDisappear {
            // A lazy row can also disappear temporarily while scrolling.
            if !opening.isCurrent { Task { try? await opening.editor.close() } }
        }
    }
}
#endif
