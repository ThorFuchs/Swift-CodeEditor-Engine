// SPDX-License-Identifier: Apache-2.0
import Foundation

/// One native view of an `EditorSession`. Views of one session share text,
/// revision and language service, but each has its own selection, focus and
/// cursor-dependent requests. Report selection and focus changes here so
/// that only this view's pending replies become obsolete. Detaching an
/// inactive view leaves the active view's requests alone.
@MainActor
public final class EditorView: Identifiable {
    public let id = UUID()
    public let session: EditorSession

    init(session: EditorSession) { self.session = session }

    /// False after `detach()` or after the session closed.
    public var isAttached: Bool { session.isAttached(id) }

    /// Start a request for this view. Another request of the same kind from
    /// this view supersedes it. Requests of other views are unaffected.
    public func begin(_ kind: RequestKind, at offset: Int) -> LanguageRequest? {
        session.begin(kind, at: offset, view: id)
    }

    /// The caret or selection moved without an edit.
    public func selectionChanged() { invalidateRequests() }

    /// End this view's pending requests, for example when it disappears
    /// for a while. Other views keep theirs.
    public func invalidateRequests() { session.invalidateRequests(of: id) }

    /// The view gained or lost focus. A focus round trip cannot revive a
    /// request that was begun before it.
    public func focusChanged() { session.viewFocusChanged(id) }

    /// The view went away. Its requests end. The session stays open.
    public func detach() { session.viewDetached(id) }
}
