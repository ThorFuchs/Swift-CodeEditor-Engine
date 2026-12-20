// SPDX-License-Identifier: Apache-2.0
import CodeEditorSession
import MarkdownSemantics
import MarkdownSession
import Observation

private struct BlockAnchor: Hashable, Sendable {
    let document: ObjectIdentifier
    let revision: DocumentRevision
    let block: BlockID
}

enum BlockFailure: Error, Equatable {
    case unavailable, busy, staleBlock, incompleteEdit, changedStructure
}

/// These operations run in one turn of the document actor. In particular,
/// changing the active block need not change the document revision.
private extension MarkdownSession {
    func select(_ id: BlockID, at revision: DocumentRevision) throws -> (DocumentSnapshot, String) {
        guard let snapshot, snapshot.revision == revision,
              let block = snapshot.block(id) else { throw BlockFailure.staleBlock }
        activate(id)
        guard let plan = blockPlan(visible: block.index..<(block.index + 1), prefetch: 0),
              let row = plan.blocks.first(where: { $0.descriptor.id == id }),
              case .source(let text) = row.action else {
            activate(nil)
            throw BlockFailure.unavailable
        }
        return (snapshot, text)
    }

    func submit(_ item: BlockWorkspace.Submission) throws -> (NativePreparation, DocumentSnapshot) {
        guard let snapshot, let activeBlock,
              item.anchor == BlockAnchor(document: ObjectIdentifier(self),
                                         revision: snapshot.revision, block: activeBlock),
              snapshot.block(activeBlock)?.span == item.range else {
            throw BlockFailure.staleBlock
        }
        if !snapshot.source.bytes[item.range].elementsEqual(item.source.text.utf8) {
            try apply(.init(base: item.anchor.revision, range: item.range, replacement: item.source.text))
        }
        guard let updated = self.snapshot, let prepared = try nativePreparation() else {
            throw BlockFailure.unavailable
        }
        return (prepared, updated)
    }

    func leave(_ id: BlockID) {
        if activeBlock == id { activate(nil) }
    }
}

/// Each opening owns a separate binding. A departing AppKit view cannot
/// write through a shared "current text" binding into the next paragraph.
@MainActor @Observable
final class BlockDraft {
    let id: BlockID
    let editor: EditorSession
    var text: String
    fileprivate var fragment: SourceFragment<BlockAnchor>

    fileprivate init(id: BlockID, text: String, document: MarkdownSession, snapshot: DocumentSnapshot) throws {
        guard let block = snapshot.block(id) else { throw BlockFailure.staleBlock }
        let editor = EditorSession(uri: "file:///sample.md/\(id).md", text: text)
        self.id = id
        self.editor = editor
        self.text = text
        self.fragment = try SourceFragment(
            anchor: BlockAnchor(document: ObjectIdentifier(document), revision: snapshot.revision, block: id),
            bytes: snapshot.source.bytes, range: block.span, source: editor.source
        )
    }
}

/// The sample host. A native edit changes only the draft. The explicit
/// Apply command is the only way this host changes the Markdown source.
@MainActor @Observable
final class BlockWorkspace {
    struct Submission: Sendable {
        fileprivate let anchor: BlockAnchor
        fileprivate let range: Range<Int>
        fileprivate let source: SourceSnapshot
    }

    let document: MarkdownSession
    private(set) var prepared: NativePreparation
    private(set) var active: BlockDraft?
    private(set) var busy = false

    init(document: MarkdownSession) async throws {
        guard let prepared = try await document.nativePreparation() else { throw BlockFailure.unavailable }
        self.document = document
        self.prepared = prepared
    }

    func begin(_ id: BlockID) async throws {
        guard !busy, active == nil else { throw BlockFailure.busy }
        busy = true
        defer { busy = false }
        let (snapshot, text) = try await document.select(id, at: prepared.revision)
        do {
            active = try BlockDraft(id: id, text: text, document: document, snapshot: snapshot)
        } catch {
            await document.leave(id)
            throw error
        }
    }

    func capture() throws -> Submission {
        guard !busy, let active else { throw BlockFailure.busy }
        let current = BlockAnchor(document: ObjectIdentifier(document), revision: prepared.revision, block: active.id)
        let draft = try active.fragment.draft(in: active.editor, current: current)
        guard draft.source.text.utf8.elementsEqual(active.text.utf8) else { throw BlockFailure.incompleteEdit }
        return Submission(anchor: current, range: draft.range, source: draft.source)
    }

    func apply(_ item: Submission) async throws {
        guard !busy, let active else { throw BlockFailure.busy }
        guard active.editor.source.opening == item.source.opening,
              active.fragment.anchor == item.anchor else { throw BlockFailure.staleBlock }
        busy = true
        defer { busy = false }
        let (next, snapshot) = try await document.submit(item)
        if active.editor.isCurrent(item.source), active.text.utf8.elementsEqual(item.source.text.utf8) {
            self.active = nil
            prepared = next
            await document.leave(active.id)
            try await active.editor.close()
            return
        }

        // Typing continued. Remap only when the same block still contains
        // exactly the submitted bytes. Preserve the newer draft on failure.
        guard let block = snapshot.block(active.id),
              snapshot.source.bytes[block.span].elementsEqual(item.source.text.utf8) else {
            throw BlockFailure.changedStructure
        }
        active.fragment = try SourceFragment(
            anchor: BlockAnchor(document: ObjectIdentifier(document), revision: snapshot.revision, block: active.id),
            bytes: snapshot.source.bytes, range: block.span, source: item.source
        )
        prepared = next
    }

    func discard() async throws {
        guard !busy, let active else { throw BlockFailure.busy }
        busy = true
        defer { busy = false }
        guard let refreshed = try await document.nativePreparation() else { throw BlockFailure.unavailable }
        self.active = nil
        prepared = refreshed
        await document.leave(active.id)
        try await active.editor.close()
    }
}
