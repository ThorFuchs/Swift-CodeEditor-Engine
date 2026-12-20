// SPDX-License-Identifier: Apache-2.0
import CodeEditorSession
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
@MainActor
final class BlockOpening {
    let editor: EditorSession
    let request: BlockCaretRequest
    let offset: Int
    private let model: MarkdownBlockEditorModel

    init(model: MarkdownBlockEditorModel, request: BlockCaretRequest) {
        self.model = model
        self.request = request
        let text = model.draft
        self.editor = EditorSession(uri: "file:///sample/\(request.block).md", text: text)
        self.offset = Self.caretOffset(request.placement, in: text)
    }

    var isCurrent: Bool {
        !editor.isClosed && model.activeBlock == request.block && model.caretRequest == request
    }

    var text: String {
        get { isCurrent ? model.draft : editor.source.text }
        set { if isCurrent { model.draft = newValue } }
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
