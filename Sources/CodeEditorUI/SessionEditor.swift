// SPDX-License-Identifier: Apache-2.0
#if UI && (os(macOS) || os(iOS))
import CodeEditorSession
import Foundation
import SwiftHighlightEditor
import SwiftUI

/// A host-owned binding plus the existing native editor. Language services
/// and change bars are optional. Attach editor modifiers to the returned view.
///
/// Pass a selection binding to follow the cursor or reveal a range, as with
/// `CodeEditor`. Its indices refer to the bound text. A selection change
/// without an edit leaves the session's revision alone and invalidates
/// cursor-dependent requests, so a late hover or completion cannot land at
/// the new location. Cursor, focus, undo and marked text stay with TextKit.
@available(macOS 27, iOS 27, *)
@MainActor
public struct SessionEditor: View {
    @Binding private var text: String
    private let selection: Binding<TextSelection?>?
    private let language: String?
    private let session: EditorSession
    private let view: EditorView?
    @State private var cursor = CursorTracker()

    public init(text: Binding<String>, language: String?, session: EditorSession) {
        _text = text
        selection = nil
        self.language = language
        self.session = session
        view = nil
    }

    /// Pass an `EditorView` from `session.makeView()` when several views
    /// show one session. Its selection, focus and requests stay separate.
    /// Bind every view to the same text. An edit in one view creates
    /// exactly one revision; the others only display it.
    public init(
        text: Binding<String>, selection: Binding<TextSelection?>,
        language: String?, session: EditorSession, view: EditorView? = nil
    ) {
        _text = text
        self.selection = selection
        self.language = language
        self.session = session
        self.view = view?.session === session ? view : nil
    }

    public var body: some View {
        // The text-storage callback also covers native undo and redo. The
        // delegate binding alone can still hold the pre-undo text at commit.
        // Both notifications converge here, with only one session revision.
        let binding = Binding(get: { text }, set: { publish($0) })
        editor(text: binding)
            .onCodeEdit { range, _, edited in
                guard !session.isClosed else { return }
                var value = edited
                value.makeContiguousUTF8()
                // Another view of this session already reported these bytes.
                // Showing them here is not a second edit.
                if !sameBytes(session.source.text, value) {
                    _ = try? session.replace(with: value, editedRange: range)
                }
                publish(value)
            }
            .onDisappear {
                if let view { view.invalidateRequests() } else { session.invalidateRequests() }
            }
    }

    @ViewBuilder
    private func editor(text: Binding<String>) -> some View {
        if let selection {
            // Both directions pass through the tracker: the editor reads the
            // host's value during an update and writes cursor movement back.
            let tracked = Binding<TextSelection?>(
                get: {
                    let value = selection.wrappedValue
                    cursor.observe(value, in: session, view: view, fromEditor: false)
                    return value
                },
                set: { value in
                    cursor.observe(value, in: session, view: view, fromEditor: true)
                    selection.wrappedValue = value
                }
            )
            CodeEditor(text: text, selection: tracked, language: language)
        } else {
            CodeEditor(text: text, language: language)
        }
    }

    private func publish(_ edited: String) {
        guard !session.isClosed else { return }
        var value = edited
        value.makeContiguousUTF8()
        guard !sameBytes(text, value) else { return }
        // A view's binding can return the value it held at the last view
        // update. Both native notifications of one edit, and every view of
        // the session, would then write the same text again. Write each
        // revision of the session's text once.
        let current = session.source
        let isSessionText = sameBytes(current.text, value)
        if isSessionText, HostWrites.shared.wrote(current, for: session) { return }
        text = value
        if isSessionText { HostWrites.shared.record(current, for: session) }
    }
}

/// Compares UTF-8 without canonical equivalence. This runs several times per
/// keystroke, so a different length answers at once and equal text compares
/// as memory. A bridged string takes the slow path.
func sameBytes(_ a: String, _ b: String) -> Bool {
    let fast = a.utf8.withContiguousStorageIfAvailable { a in
        b.utf8.withContiguousStorageIfAvailable { b in
            guard a.count == b.count else { return false }
            guard let left = a.baseAddress, let right = b.baseAddress else { return a.isEmpty }
            return left == right || memcmp(left, right, a.count) == 0
        }
    }
    return (fast ?? nil) ?? a.utf8.elementsEqual(b.utf8)
}

/// The last session revision each session's views wrote to the host.
@MainActor
final class HostWrites {
    static let shared = HostWrites()
    private struct Entry {
        weak var session: EditorSession?
        var opening: UUID
        var revision: UInt64
    }
    private var entries: [ObjectIdentifier: Entry] = [:]

    func wrote(_ source: SourceSnapshot, for session: EditorSession) -> Bool {
        guard let entry = entries[ObjectIdentifier(session)], entry.session === session else { return false }
        return entry.opening == source.opening && entry.revision == source.revision
    }

    func record(_ source: SourceSnapshot, for session: EditorSession) {
        entries = entries.filter { $0.value.session != nil }
        entries[ObjectIdentifier(session)] = Entry(session: session, opening: source.opening, revision: source.revision)
    }
}

/// Distinguishes a cursor move from the selection change that follows an
/// edit. The native editor publishes its selection one run loop turn after
/// the edit, when a completion request for the new text may already be
/// pending. That request must survive. A move at an unchanged revision, or
/// any selection the host sets, makes cursor-dependent replies obsolete.
@MainActor
final class CursorTracker {
    private var seen: TextSelection?
    private var position: (opening: UUID, revision: UInt64)?

    func observe(_ value: TextSelection?, in session: EditorSession, view: EditorView?, fromEditor: Bool) {
        let current = (session.source.opening, session.source.revision)
        guard value != seen else {
            if position == nil { position = current }
            return
        }
        seen = value
        let moved = position.map { $0.opening == current.0 && $0.revision == current.1 } ?? true
        if !fromEditor || moved {
            if let view { view.selectionChanged() } else { session.invalidateRequests() }
        }
        position = current
    }
}
#endif
