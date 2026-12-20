// SPDX-License-Identifier: Apache-2.0
import CodeEditorLSP
import CodeEditorSession
import Foundation
import Observation
import MarkdownSemantics
import MarkdownSession
import MarkdownSessionEditing
import SwiftUIMDEditorCore

/// The model owns navigation and the commit queue. Its backend applies
/// changes to the one session that opened the original document bytes.
@MainActor
public final class BlockDocument {
    public let session: MarkdownSession
    public let model: MarkdownBlockEditorModel

    public init(source: String) async throws {
        let session = MarkdownSession()
        try await session.open(SourceText(source))
        let backend = SessionEditorBackend(session: session)
        let revision = try await backend.currentRevision()
        self.session = session
        self.model = MarkdownBlockEditorModel(
            revision: revision, backend: backend, policy: .continuousCaret
        )
    }
}

/// A row can leave and return with the same block ID before a stale
/// native callback arrives. The model issues a fresh caret generation
/// whenever it binds a draft, including a return to the same block.
@MainActor @Observable
final class BlockOpening {
    let editor: EditorSession
    let request: BlockCaretRequest
    let offset: Int
    let fence: CodeFence?
    private var codeBody: String?
    private let model: MarkdownBlockEditorModel

    init(
        model: MarkdownBlockEditorModel, request: BlockCaretRequest,
        registry: LanguageServiceRegistry = .blockPilot()
    ) {
        self.model = model
        self.request = request
        // An older prepared occurrence is not evidence for a new draft.
        // Fall back to the full Markdown source until they agree.
        let raw = model.draft
        let row = model.rows.first { $0.id == request.block }
        let fence = row.flatMap { row -> CodeFence? in
            guard let source = model.document.source(of: row.block),
                  source.utf8.elementsEqual(raw.utf8) else { return nil }
            return CodeFence(row.block, source: raw, registry: registry)
        }
        let text = fence?.body ?? raw
        self.fence = fence
        self.codeBody = fence?.body
        let suffix = fence?.route.fileExtension ?? "md"
        let uri = "file:///sample/\(UUID().uuidString).\(suffix)"
        self.editor = EditorSession(uri: uri, text: text)
        self.offset = Self.caretOffset(request.placement, in: text)
    }

    var isCurrent: Bool {
        !editor.isClosed && model.activeBlock == request.block && model.caretRequest == request
    }

    var text: String {
        get { isCurrent ? (codeBody ?? model.draft) : editor.source.text }
        set {
            guard isCurrent else { return }
            if let fence {
                codeBody = newValue
                model.draft = fence.wrapping(newValue)
            } else {
                model.draft = newValue
            }
        }
    }

    /// The navigator clamps the column to the destination line. A valid
    /// column in the old line can land inside an emoji or combining sequence.
    static func caretOffset(_ placement: BlockCaretPlacement, in text: String) -> Int {
        let target = placement.utf16Offset(in: text)
        var position = 0
        for character in text {
            let next = position + character.utf16.count
            if next > target { break }
            position = next
            if position == target { break }
        }
        return position
    }
}
