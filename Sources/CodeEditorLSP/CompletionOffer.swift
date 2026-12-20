// SPDX-License-Identifier: Apache-2.0
#if LSP
import CodeEditorSession
import Foundation
import SwiftHighlight

/// Keep the request alive until a host actually accepts a completion.
/// A result can become stale between the server's reply and a menu click.
public struct CompletionOffer: Sendable {
    public let candidates: [CodeCompletion]
    private let request: LanguageRequest

    init(candidates: [CodeCompletion], request: LanguageRequest) {
        self.candidates = candidates
        self.request = request
    }

    /// Select by index into candidates. Delegate snippet expansion, selection
    /// and prefix matching to SwiftHighlight. The host owns the undo step.
    @MainActor
    public func accept(
        at index: Int, in session: EditorSession
    ) -> (range: NSRange, replacement: String, stops: [NSRange])? {
        guard session.accepts(request), candidates.indices.contains(index) else { return nil }
        let candidate = candidates[index]
        guard request.source.utf8Range(for: candidate.range) != nil else { return nil }
        let list = CodeCompletionList([candidate], text: request.source.text,
                                      insertionPoint: request.utf16Offset)
        guard let edit = list.accept(insertionPoint: request.utf16Offset),
              request.source.utf8Range(for: edit.range) != nil,
              session.consume(request) else { return nil }
        return edit
    }
}
#endif
