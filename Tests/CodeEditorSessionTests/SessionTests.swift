// SPDX-License-Identifier: Apache-2.0
import CodeEditorSession
import Foundation
import Testing

@MainActor
private final class Probe: DocumentService {
    enum Failure: Error { case unavailable }
    private let shouldFail: Bool
    private let pause: Bool
    private var resumeOpen: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?
    private(set) var opened: SourceSnapshot?
    private(set) var edits: [SourceEdit] = []
    private(set) var closes = 0

    init(pause: Bool = false, fail: Bool = false) {
        self.pause = pause
        self.shouldFail = fail
    }

    func open(_ source: SourceSnapshot) async throws {
        opened = source
        observer?.resume()
        if pause { await withCheckedContinuation { resumeOpen = $0 } }
        if shouldFail { throw Failure.unavailable }
    }

    func waitForOpen() async {
        if opened == nil { await withCheckedContinuation { observer = $0 } }
    }

    func release() { resumeOpen?.resume() }
    func enqueue(_ edit: SourceEdit) { edits.append(edit) }
    func close() async throws { closes += 1 }
}

@MainActor
struct SessionTests {
    @Test func catchUpUsesTheActualOpenedText() async throws {
        let session = EditorSession(uri: "file:///test", text: "abcde")
        let probe = Probe(pause: true)
        let opening = Task { try await session.start(probe) }
        await probe.waitForOpen()
        try session.replace(with: "abcd")
        try session.replace(with: "abc")
        #expect(session.begin(.hover, at: 0) == nil)
        #expect(probe.edits.isEmpty)
        probe.release()
        try await opening.value
        #expect(probe.opened?.text == "abcde")
        #expect(probe.edits.count == 1)
        let edit = try #require(probe.edits.first)
        #expect(edit.snapshot.text == "abc")
        #expect(edit.changeInLength == -2)
        #expect(edit.editedRange == NSRange(location: 0, length: 3))
        #expect(session.begin(.completion, at: 3)?.source.revision == 2)
        try await session.close()
    }

    @Test func oldTextReturningDoesNotReviveAnAnswer() async throws {
        let session = EditorSession(uri: "file:///test", text: "A")
        let probe = Probe()
        try await session.start(probe)
        #expect(probe.edits.isEmpty)
        let old = try #require(session.begin(.completion, at: 1))
        try session.replace(with: "B")
        try session.replace(with: "A")
        #expect(!session.accepts(old))
        let current = try #require(session.begin(.completion, at: 1))
        try await session.stop()
        try await session.start(Probe())
        #expect(!session.accepts(current))
        try await session.close()
        let reopened = EditorSession(uri: "file:///test", text: "A")
        #expect(!reopened.isCurrent(old.source))
        #expect(!session.isCurrent(session.source))
        #expect(throws: EditorSession.Failure.closed) { try session.replace(with: "C") }
    }

    @Test func viewLifetimeAndComparisonAreIndependent() async throws {
        let session = EditorSession(uri: "file:///test", text: "abc")
        try await session.start(Probe())
        session.setComparisonBase("a")
        let first = try #require(session.comparison())
        let old = try #require(session.begin(.completion, at: 0))
        let hover = try #require(session.begin(.hover, at: 1))
        let next = try #require(session.begin(.completion, at: 2))
        #expect(!session.accepts(old))
        #expect(session.accepts(hover))
        session.setComparisonBase("a")
        #expect(!session.accepts(first))
        #expect(session.accepts(next))
        let second = try #require(session.comparison())
        session.invalidateRequests()
        #expect(!session.accepts(hover))
        #expect(session.accepts(second))
        try session.replace(with: "abcd")
        #expect(!session.accepts(second))
        try await session.close()
        #expect(session.comparison() == nil)
    }

    @Test func independentSourcesAndUTF16() async throws {
        let main = EditorSession(uri: "file:///main.typ", text: "abc")
        let part = EditorSession(uri: "file:///part.typ", text: "a😀")
        let probe = Probe()
        try await main.start(Probe())
        try await part.start(probe)
        #expect(part.begin(.hover, at: 2) == nil)
        #expect(part.begin(.hover, at: -1) == nil)
        #expect(part.begin(.hover, at: 4) == nil)
        #expect(part.begin(.hover, at: Int.max) == nil)
        let ticket = try #require(part.begin(.hover, at: 3))
        #expect(!main.accepts(ticket))
        try main.replace(with: "edited")
        #expect(part.accepts(ticket))
        try part.replace(with: "a", editedRange: NSRange(location: 1, length: 0))
        #expect(probe.edits.first?.changeInLength == -2)
        #expect(probe.edits.first?.editedRange.location == 1)
        try part.replace(with: "e\u{301}", editedRange: NSRange(location: NSNotFound, length: 2))
        #expect(probe.edits.last?.editedRange == NSRange(location: 0, length: 2))
        try part.replace(with: "é")
        #expect(probe.edits.last?.changeInLength == -1)
        try await part.close()
        try await main.close()
    }

    @Test func closeDuringStartCannotResurrectService() async throws {
        let session = EditorSession(uri: "file:///test", text: "abc")
        let probe = Probe(pause: true)
        let opening = Task { try await session.start(probe) }
        await probe.waitForOpen()
        let closing = Task { try await session.close() }
        while !session.isClosed { await Task.yield() }
        probe.release()
        try await closing.value
        await #expect(throws: CancellationError.self) { try await opening.value }
        #expect(probe.closes == 1)
        #expect(session.serviceState == .offline)
        #expect(session.begin(.definition, at: 0) == nil)
    }

    @Test func failedProviderLeavesEditingAvailable() async throws {
        let session = EditorSession(uri: "file:///test", text: "a")
        let failed = Probe(fail: true)
        await #expect(throws: Probe.Failure.self) { try await session.start(failed) }
        #expect(failed.closes == 1)
        try session.replace(with: "b")
        let retry = Probe()
        try await session.start(retry)
        #expect(retry.opened?.text == "b")
        await #expect(throws: EditorSession.Failure.serviceBusy) { try await session.start(Probe()) }
        try await session.close()
    }

    @Test func stoppingTwiceWhileOpeningClosesOnlyOnce() async throws {
        let session = EditorSession(uri: "file:///example", text: "initial")
        let probe = Probe(pause: true)
        let opening = Task { try await session.start(probe) }
        await probe.waitForOpen()
        let stop = Task { try await session.stop() }
        while session.serviceState != .stopping { await Task.yield() }
        try session.replace(with: "still editing")
        let second = Task { try await session.stop() }
        probe.release()
        try await stop.value
        try await second.value
        await #expect(throws: CancellationError.self) { try await opening.value }
        #expect(probe.closes == 1)
        #expect(probe.edits.isEmpty)
        let next = Probe()
        try await session.start(next)
        #expect(next.opened?.text == "still editing")
        try await session.close()
    }

    @Test func everyWholeReplacementReconstructsTheNewSource() async throws {
        let probe = Probe()
        let session = EditorSession(uri: "file:///test", text: "")
        try await session.start(probe)
        for before in 0...16 {
            for after in 0...16 {
                let old = String(repeating: "a", count: before)
                let new = String(repeating: "b", count: after)
                try session.replace(with: old)
                try session.replace(with: new)
                let change = try #require(probe.edits.last)
                let range = change.editedRange
                let original = NSRange(location: range.location, length: range.length - change.changeInLength)
                let replacement = (change.snapshot.text as NSString).substring(with: range)
                #expect((old as NSString).replacingCharacters(in: original, with: replacement) == new)
            }
        }
        try await session.close()
    }
}
