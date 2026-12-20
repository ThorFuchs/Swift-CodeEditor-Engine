// SPDX-License-Identifier: Apache-2.0
#if Diff
import CodeEditorSession
import SwiftDiff
import SwiftDiffHighlight
import SwiftHighlight

/// Compute from immutable inputs on a worker. Apply on the main actor only
/// if both the source revision and the comparison base are still current.
public struct ChangeBars: Sendable {
    private let input: Comparison
    private let changes: [TextChange]

    public init(_ input: Comparison) {
        self.input = input
        changes = TextDiff(old: input.base, new: input.source.text).changes
    }

    @MainActor
    public func decorations(
        in session: EditorSession, preserving existing: CodeLineDecorations = CodeLineDecorations()
    ) -> CodeLineDecorations? {
        guard session.accepts(input) else { return nil }
        var result = existing
        result.setChangeBars(changes)
        return result
    }
}
#endif
