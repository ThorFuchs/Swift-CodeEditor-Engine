// SPDX-License-Identifier: Apache-2.0
import MarkdownSemantics
import MarkdownSession

private enum DraftFailure: Error { case noActiveSource, lostDraft, changedOtherBytes }

extension MarkdownPilot {
    @MainActor
    static func verifyDraft(in document: MarkdownSession, block: BlockID) async throws {
        let workspace = try await BlockWorkspace(document: document)
        try await workspace.begin(block)
        guard let before = await document.snapshot, let descriptor = before.block(block),
              let draft = workspace.active else { throw DraftFailure.noActiveSource }

        // Simulate the two notifications from the native view. Its edit
        // observer advances the session and its binding supplies the draft.
        let text = draft.text
        func type(_ value: String) throws {
            try draft.editor.replace(with: value)
            draft.text = value
        }
        try type("Draft " + text)
        try type("Revised " + text)
        let submitted = try workspace.capture()
        let newer = "A " + draft.text
        try type(newer)
        try await workspace.apply(submitted)
        guard workspace.active === draft, draft.text == newer, draft.editor.source.text == newer else {
            throw DraftFailure.lostDraft
        }
        var expected = before.source.bytes
        expected.replaceSubrange(descriptor.span, with: ("Revised " + text).utf8)
        guard let after = await document.snapshot, after.source.bytes == expected,
              let accepted = after.block(block) else { throw DraftFailure.changedOtherBytes }
        try await workspace.apply(workspace.capture())
        expected.replaceSubrange(accepted.span, with: newer.utf8)
        guard let final = await document.snapshot, draft.editor.isClosed, workspace.active == nil,
              final.source.bytes == expected, final.revision.number == before.revision.number + 2 else {
            throw DraftFailure.lostDraft
        }
        print("active paragraph | two edits committed together | newer draft preserved and committed separately")
    }
}
