// SPDX-License-Identifier: Apache-2.0
import CodeEditorSession
import MarkdownSemantics
import MarkdownSession

/// The host owns the active block and decides when to submit a draft.
private struct BlockAnchor: Hashable, Sendable {
    let document: ObjectIdentifier
    let revision: DocumentRevision
    let block: BlockID
}

private enum DraftFailure: Error { case noActiveSource, staleBlock, lostDraft, changedOtherBytes }

extension MarkdownPilot {
    @MainActor
    static func verifyDraft(in document: MarkdownSession, block: BlockID) async throws {
        await document.activate(block)
        guard let before = await document.snapshot, let descriptor = before.block(block),
              let plan = await document.blockPlan(visible: descriptor.index..<(descriptor.index + 1), prefetch: 0),
              plan.revision == before.revision,
              let active = plan.blocks.first(where: { $0.descriptor.id == block }),
              case .source(let text) = active.action else { throw DraftFailure.noActiveSource }

        let editor = EditorSession(uri: "file:///paragraph.md", text: text)
        let identity = ObjectIdentifier(document)
        let anchor = BlockAnchor(document: identity, revision: before.revision, block: block)
        let fragment = try SourceFragment(
            anchor: anchor, bytes: before.source.bytes, range: descriptor.span, source: editor.source
        )

        // Simulate two edits and capture one submission. Its offsets belong
        // to the draft, so the host replaces the complete original block.
        try editor.replace(with: "Draft " + text)
        try editor.replace(with: "Revised " + text)
        guard let live = await document.snapshot, let currentBlock = await document.activeBlock
        else { throw DraftFailure.staleBlock }
        let current = BlockAnchor(document: identity, revision: live.revision, block: currentBlock)
        let submitted = try fragment.draft(in: editor, current: current)

        // Another edit arrives before the host acknowledges the save.
        // Keep it local and never overwrite it with the older response.
        let newer = "A " + submitted.source.text
        try editor.replace(with: newer)
        let delta = try await document.apply(.init(
            base: anchor.revision, range: submitted.range, replacement: submitted.source.text
        ))
        guard !editor.isCurrent(submitted.source), editor.source.text == newer else {
            throw DraftFailure.lostDraft
        }
        var expected = before.source.bytes
        expected.replaceSubrange(descriptor.span, with: ("Revised " + text).utf8)
        guard let after = await document.snapshot, after.source.bytes == expected,
              delta.changed == [block] else { throw DraftFailure.changedOtherBytes }
        // The same block survived and the writer accepted exactly our bytes.
        // Advance the mapping from that acknowledged snapshot and submit the
        // pending draft separately. No inferred merge or offset reuse.
        guard let acceptedBlock = after.block(block), after.revision == delta.revision else {
            throw DraftFailure.staleBlock
        }
        let accepted = BlockAnchor(document: identity, revision: after.revision, block: block)
        let next = try SourceFragment(
            anchor: accepted, bytes: after.source.bytes,
            range: acceptedBlock.span, source: submitted.source
        )
        guard let latest = await document.snapshot, let selected = await document.activeBlock else {
            throw DraftFailure.staleBlock
        }
        let activeNow = BlockAnchor(document: identity, revision: latest.revision, block: selected)
        let pending = try next.draft(in: editor, current: activeNow)
        try await document.apply(.init(
            base: accepted.revision, range: pending.range, replacement: pending.source.text
        ))
        expected.replaceSubrange(acceptedBlock.span, with: newer.utf8)
        guard let final = await document.snapshot, editor.isCurrent(pending.source),
              final.source.bytes == expected, final.revision.number == before.revision.number + 2 else {
            throw DraftFailure.lostDraft
        }
        print("active paragraph | two edits committed together | newer draft preserved and committed separately")
        try await editor.close()
        await document.activate(nil)
    }
}
