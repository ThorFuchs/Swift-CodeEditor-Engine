// SPDX-License-Identifier: Apache-2.0
import Foundation

extension SourceSnapshot {
    /// Convert a TextKit range into local byte offsets. Boundaries may lie
    /// between Unicode scalars in a grapheme, never inside a surrogate pair.
    public func utf8Range(for range: NSRange) -> Range<Int>? {
        let units = text.utf16
        let count = units.count
        guard range.location >= 0, range.location <= count,
              range.length >= 0, range.length <= count - range.location else { return nil }

        let start = units.index(units.startIndex, offsetBy: range.location)
        let end = units.index(start, offsetBy: range.length)
        let bytes = text.utf8
        guard let lower = start.samePosition(in: bytes),
              let upper = end.samePosition(in: bytes) else { return nil }
        return bytes.distance(from: bytes.startIndex, to: lower)..<bytes.distance(from: bytes.startIndex, to: upper)
    }
}

/// A literal slice of a host document at one revision. Supply an anchor
/// identifying the document opening, revision and occurrence. The host
/// chooses the slice and owns the final compare-and-apply operation.
public struct SourceFragment<Anchor: Hashable & Sendable>: Sendable {
    public enum Failure: Error, Equatable {
        case invalidHostRange, sourceMismatch, staleAnchor, staleSource, invalidLocalRange
    }

    public let anchor: Anchor
    public let originalRange: Range<Int>
    private let initial: SourceSnapshot

    /// Verify the actual bytes, including line endings and Unicode spelling.
    /// No search, normalization, delimiter stripping or parsing takes place.
    public init(anchor: Anchor, bytes: [UInt8], range: Range<Int>, source: SourceSnapshot) throws(Failure) {
        func boundary(_ i: Int) -> Bool {
            i >= 0 && i <= bytes.count && (i == bytes.count || bytes[i] & 0xC0 != 0x80)
        }
        guard range.lowerBound <= range.upperBound, boundary(range.lowerBound),
              boundary(range.upperBound) else { throw .invalidHostRange }
        guard bytes[range].elementsEqual(source.text.utf8) else { throw .sourceMismatch }
        self.anchor = anchor
        originalRange = range
        initial = source
    }

    /// Map an edit against the unmodified fragment. After local edits use
    /// draft(in:current:) or create a fresh mapping from the host snapshot.
    @MainActor
    public func originalRange(
        for local: NSRange, in session: EditorSession, current: Anchor
    ) throws(Failure) -> Range<Int> {
        guard current == anchor else { throw .staleAnchor }
        guard session.isCurrent(initial) else { throw .staleSource }
        guard let range = initial.utf8Range(for: local) else { throw .invalidLocalRange }
        let start = originalRange.lowerBound
        return (start + range.lowerBound)..<(start + range.upperBound)
    }

    /// A locally edited draft replaces its complete original slice. Capture
    /// the snapshot so the host can avoid clearing a newer draft after await.
    @MainActor
    public func draft(
        in session: EditorSession, current: Anchor
    ) throws(Failure) -> (range: Range<Int>, source: SourceSnapshot) {
        guard current == anchor else { throw .staleAnchor }
        guard !session.isClosed, session.source.opening == initial.opening else { throw .staleSource }
        return (originalRange, session.source)
    }
}
