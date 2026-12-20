// SPDX-License-Identifier: Apache-2.0
#if os(macOS) || os(iOS)
import CodeEditorSession
import CodeEditorUI
import SwiftHighlightEditor
import SwiftHighlightSwiftUI
import SwiftUI
import SwiftUIMDEditor

/// One native editor inside the upstream block view. The surrounding
/// Markdown rows use the model's prepared document and remain rendered.
public struct BlockPage: View {
    private let document: BlockDocument

    public init(document: BlockDocument) {
        self.document = document
    }

    public var body: some View {
        let model = document.model
        MarkdownBlockEditor(model, editor: { input in
            if let request = input.caret {
                ActiveRow(input: input, model: model, request: request)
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

    init(model: MarkdownBlockEditorModel, request: BlockCaretRequest) {
        let opening = BlockOpening(model: model, request: request)
        self.opening = opening
        self.focus = CodeEditorFocusRequest(insertionPoint: opening.offset)
    }
}

private struct ActiveRow: View {
    let input: MarkdownBlockEditorInput
    @StateObject private var state: NativeInput

    init(input: MarkdownBlockEditorInput, model: MarkdownBlockEditorModel, request: BlockCaretRequest) {
        self.input = input
        _state = StateObject(wrappedValue: NativeInput(model: model, request: request))
    }

    var body: some View {
        let opening = state.opening
        let text = Binding(get: { opening.text }, set: { opening.text = $0 })
        SessionEditor(text: text, language: "markdown", session: opening.editor)
            .codeLineNumbers(false)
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
            .onDisappear {
                // A lazy row can also disappear temporarily while scrolling.
                let retired = opening
                if !retired.isCurrent { Task { try? await retired.editor.close() } }
            }
    }
}
#endif
