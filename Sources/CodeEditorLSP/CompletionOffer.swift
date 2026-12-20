// SPDX-License-Identifier: Apache-2.0
#if LSP
import CodeEditorSession
import Foundation
import SwiftHighlight

/// Keep the request alive until a host actually accepts a completion.
/// A result can become stale between the server's reply and a menu click.
///
/// A menu usually filters, ranks and merges server rows with local words,
/// so a visible row number is not an index into `candidates`. Keep each
/// server row's `Entry` with the row and accept that entry. Labels are not
/// identifiers either: two candidates can share a label and differ in text.
public struct CompletionOffer: Sendable, Identifiable {
    /// One server candidate with its origin: this offer and its index in
    /// the server's original order.
    public struct Entry: Sendable, Hashable, Identifiable {
        public struct ID: Sendable, Hashable {
            public let offer: UUID
            public let index: Int
        }
        public let id: ID
        public let candidate: CodeCompletion

        public static func == (lhs: Entry, rhs: Entry) -> Bool { lhs.id == rhs.id }
        public func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    /// An accepted candidate, expanded once against the request's source.
    public struct Acceptance: Sendable, Equatable {
        /// The UTF-16 range of the request's source to replace.
        public let range: NSRange
        public let replacement: String
        /// Snippet fields in the text after insertion, in tab order with
        /// the final position last. Apply them as selections, never expand
        /// the snippet again.
        public let stops: [NSRange]
        /// The text that `range` held when the server answered. A native
        /// replacement must find exactly these characters.
        public let expectedText: String
        let opening: UUID
        let revision: UInt64

        public init(range: NSRange, replacement: String, stops: [NSRange], expectedText: String,
                    source: SourceSnapshot) {
            self.range = range
            self.replacement = replacement
            self.stops = stops
            self.expectedText = expectedText
            opening = source.opening
            revision = source.revision
        }

        /// Whether the session still holds the revision this acceptance was
        /// computed for. Check right before a native view applies it: the
        /// expected-text guard alone cannot tell an equal word that moved.
        @MainActor
        public func isCurrent(in session: EditorSession) -> Bool {
            !session.isClosed && session.source.opening == opening && session.source.revision == revision
        }
    }

    public let id = UUID()
    public let candidates: [CodeCompletion]
    public var entries: [Entry] {
        candidates.indices.map { Entry(id: .init(offer: id, index: $0), candidate: candidates[$0]) }
    }
    private let request: LanguageRequest

    init(candidates: [CodeCompletion], request: LanguageRequest) {
        self.candidates = candidates
        self.request = request
    }

    /// Whether the offer can still be accepted. Check before showing rows
    /// that arrived late. Acceptance checks again.
    @MainActor
    public func isCurrent(in session: EditorSession) -> Bool { session.accepts(request) }

    /// Accept one entry of this offer. Returns nil, and consumes nothing,
    /// if the entry belongs to another offer or the request is no longer
    /// current: a newer request, an edit, undo, cursor or focus change,
    /// service restart or reopening. Succeeds at most once per offer.
    @MainActor
    public func accept(_ entry: Entry, in session: EditorSession) -> Acceptance? {
        guard entry.id.offer == id, candidates.indices.contains(entry.id.index),
              candidates[entry.id.index] == entry.candidate else { return nil }
        return accept(index: entry.id.index, in: session)
    }

    /// Select by index into the original `candidates`. Prefer
    /// `accept(_:in:)` when a menu filters or reorders rows.
    @MainActor
    public func accept(
        at index: Int, in session: EditorSession
    ) -> (range: NSRange, replacement: String, stops: [NSRange])? {
        accept(index: index, in: session).map { ($0.range, $0.replacement, $0.stops) }
    }

    @MainActor
    private func accept(index: Int, in session: EditorSession) -> Acceptance? {
        guard session.accepts(request), candidates.indices.contains(index) else { return nil }
        let candidate = candidates[index]
        guard request.source.utf8Range(for: candidate.range) != nil else { return nil }
        // Swift Highlight expands the snippet and checks the prefix against
        // the exact text the server answered for.
        let list = CodeCompletionList([candidate], text: request.source.text,
                                      insertionPoint: request.utf16Offset)
        guard let edit = list.accept(insertionPoint: request.utf16Offset),
              request.source.utf8Range(for: edit.range) != nil,
              session.consume(request) else { return nil }
        let expected = (request.source.text as NSString).substring(with: edit.range)
        return Acceptance(range: edit.range, replacement: edit.replacement,
                          stops: edit.stops, expectedText: expected, source: request.source)
    }
}
#endif
