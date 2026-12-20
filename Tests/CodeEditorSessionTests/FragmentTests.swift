// SPDX-License-Identifier: Apache-2.0
import CodeEditorSession
import Foundation
import Testing

@MainActor
struct FragmentTests {
    struct Anchor: Hashable, Sendable {
        let document: Int
        let revision: Int
        let occurrence: Int
    }
    typealias Fragment = SourceFragment<Anchor>
    private let second = Anchor(document: 1, revision: 1, occurrence: 2)

    @Test func duplicateTextUsesTheChosenOriginalSlice() throws {
        let prefix = "\u{FEFF}# Ü\r\n\r\n$😀e\u{301}+x$ and $"
        let content = "😀e\u{301}+x"
        let original = Array((prefix + content + "$\r\n").utf8)
        let start = prefix.utf8.count
        let session = EditorSession(uri: "file:///second", text: content)
        let map = try Fragment(anchor: second, bytes: original, range: start..<(start + content.utf8.count),
                               source: session.source)
        let result = try map.originalRange(for: NSRange(location: 5, length: 1), in: session, current: second)
        #expect(result == (start + 8)..<(start + 9))
        var bytes = original
        bytes.replaceSubrange(result, with: "z".utf8)
        #expect(bytes == Array((prefix + "😀e\u{301}+z$\r\n").utf8))
        #expect(try map.originalRange(for: NSRange(location: 0, length: 0), in: session,
                                      current: second) == start..<start)
        #expect(try map.originalRange(for: NSRange(location: 6, length: 0), in: session,
                                      current: second) == (start + 9)..<(start + 9))
    }

    @Test func mappingRespectsEveryUnicodeScalarBoundary() {
        let value = "a😀e\u{301}\r\nβ\u{2028}b"
        let source = EditorSession(uri: "file:///unicode", text: value).source
        // Explicit UTF-16 to UTF-8 table. The omitted offset 2 is inside 😀.
        let offsets = [0: 0, 1: 1, 3: 5, 4: 6, 5: 8, 6: 9, 7: 10, 8: 12, 9: 15, 10: 16]
        for lo in 0...10 {
            for hi in lo...10 {
                let actual = source.utf8Range(for: NSRange(location: lo, length: hi - lo))
                if let lower = offsets[lo], let upper = offsets[hi] {
                    #expect(actual == lower..<upper)
                } else {
                    #expect(actual == nil)
                }
            }
        }
    }

    @Test func invalidRangesNeverReachTheParent() throws {
        let session = EditorSession(uri: "file:///fragment", text: "😀")
        let bytes = Array("a😀b".utf8)
        let map = try Fragment(anchor: second, bytes: bytes, range: 1..<5, source: session.source)
        for span in [NSRange(location: -1, length: 0), NSRange(location: 0, length: -1),
                     NSRange(location: NSNotFound, length: 1), NSRange(location: 1, length: Int.max),
                     NSRange(location: 1, length: 0), NSRange(location: 0, length: 1),
                     NSRange(location: 0, length: 3), NSRange(location: 3, length: 0)] {
            #expect(throws: Fragment.Failure.invalidLocalRange) {
                try map.originalRange(for: span, in: session, current: second)
            }
        }
        for span in [-1..<0, 0..<Int.max, 2..<2, 1..<4] {
            #expect(throws: Fragment.Failure.invalidHostRange) {
                try Fragment(anchor: second, bytes: bytes, range: span, source: session.source)
            }
        }
    }

    @Test func equalStringsWithDifferentBytesAreRefused() {
        let session = EditorSession(uri: "file:///fragment", text: "é")
        let decomposed = "e\u{301}"
        #expect(decomposed == session.source.text)
        #expect(throws: Fragment.Failure.sourceMismatch) {
            try Fragment(anchor: second, bytes: Array(decomposed.utf8),
                         range: 0..<decomposed.utf8.count, source: session.source)
        }
    }

    @Test func revisionOpeningAndOccurrenceAreIndependent() async throws {
        let session = EditorSession(uri: "file:///fragment", text: "a")
        let map = try Fragment(anchor: second, bytes: Array("$a$".utf8), range: 1..<2, source: session.source)
        for changed in [Anchor(document: 2, revision: 1, occurrence: 2),
                        Anchor(document: 1, revision: 2, occurrence: 2),
                        Anchor(document: 1, revision: 1, occurrence: 1)] {
            #expect(throws: Fragment.Failure.staleAnchor) {
                try map.originalRange(for: NSRange(location: 0, length: 1), in: session, current: changed)
            }
            #expect(throws: Fragment.Failure.staleAnchor) { try map.draft(in: session, current: changed) }
        }
        let other = EditorSession(uri: session.source.uri, text: "a")
        #expect(throws: Fragment.Failure.staleSource) { try map.draft(in: other, current: second) }
        try session.replace(with: "abc")
        let draft = try map.draft(in: session, current: second)
        #expect(draft.range == 1..<2)
        #expect(draft.source.text == "abc")
        try session.replace(with: "a")
        #expect(!session.isCurrent(draft.source))
        #expect(throws: Fragment.Failure.staleSource) {
            try map.originalRange(for: NSRange(location: 0, length: 1), in: session, current: second)
        }
        try await session.close()
        #expect(throws: Fragment.Failure.staleSource) { try map.draft(in: session, current: second) }
    }
}
