// SPDX-License-Identifier: Apache-2.0
import Foundation

/// A host-supplied value, valid for one opening of a source. The URI alone
/// cannot distinguish two openings. Revision numbers are local, not LSP versions.
public struct SourceSnapshot: Sendable {
    public let uri: String
    public let opening: UUID
    public let revision: UInt64
    public let text: String
}

/// Describes the replacement in the new text, like NSTextStorage.
/// The old length always comes from the previously delivered snapshot.
public struct SourceEdit: Sendable {
    public let snapshot: SourceSnapshot
    public let editedRange: NSRange
    public let changeInLength: Int

    init(from old: SourceSnapshot, to new: SourceSnapshot, range: NSRange? = nil) {
        snapshot = new
        let count = new.text.utf16.count
        changeInLength = count - old.text.utf16.count
        // The native host supplies an accurate contiguous edit. A missing or
        // impossible range falls back to one whole-document replacement.
        if let range, range.location >= 0, range.location <= count,
           range.length >= 0, range.length <= count - range.location,
           range.length >= changeInLength {
            editedRange = range
        } else {
            editedRange = NSRange(location: 0, length: count)
        }
    }
}

/// One binding per document. A host may share the underlying server across
/// many bindings. The provider owns protocol versions and ordered delivery.
@MainActor
public protocol DocumentService: AnyObject {
    func open(_ source: SourceSnapshot) async throws
    /// Enqueue synchronously before the next request can start.
    func enqueue(_ edit: SourceEdit)
    /// Release the document, including any partially opened state on failure.
    func close() async throws
}

/// The host invalidates cursor requests on movement or detachment.
public enum RequestKind: Sendable, Hashable {
    case completion, hover, definition
}

public struct LanguageRequest: Sendable {
    public let source: SourceSnapshot
    public let kind: RequestKind
    public let utf16Offset: Int
    let id: UUID
    /// The view that asked, if any, and its focus generation at the time.
    let view: UUID?
    let focusGeneration: UInt64
}

struct RequestKey: Hashable {
    let kind: RequestKind
    let view: UUID?
}

/// Independent from language requests. A base change invalidates a diff even
/// when no source text has changed.
public struct Comparison: Sendable {
    public let source: SourceSnapshot
    public let base: String
    let baseID: UUID
}
