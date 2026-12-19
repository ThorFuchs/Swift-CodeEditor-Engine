// SPDX-License-Identifier: Apache-2.0
#if os(macOS) || os(iOS)
import CodeEditorSession
import SwiftHighlightEditor
import SwiftUI

/// A host-owned binding plus the existing native editor. Language services
/// and change bars are optional. Attach editor modifiers to the returned view.
@available(macOS 27, iOS 27, *)
@MainActor
public struct SessionEditor: View {
    @Binding private var text: String
    private let language: String?
    private let session: EditorSession

    public init(text: Binding<String>, language: String?, session: EditorSession) {
        _text = text
        self.language = language
        self.session = session
    }

    public var body: some View {
        CodeEditor(text: $text, language: language)
            .onCodeEdit { range, _, value in
                guard !session.isClosed else { return }
                _ = try? session.replace(with: value, editedRange: range)
            }
            .onDisappear { session.invalidateRequests() }
    }
}
#endif
