// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Coordinates one host document across text view lifetimes. All transitions
/// run on the main actor. Expensive analysis can use the Sendable snapshots.
@MainActor
public final class EditorSession {
    public enum Failure: Error, Equatable { case closed, serviceBusy }
    public enum ServiceState: Equatable, Sendable { case offline, starting, ready, stopping }

    public private(set) var source: SourceSnapshot
    public private(set) var serviceState: ServiceState = .offline
    public private(set) var isClosed = false

    private var service: (any DocumentService)?
    private var openingTask: Task<Void, any Error>?
    private var stoppingTask: Task<Void, any Error>?
    private var generation: UInt64 = 0
    private var requests: [RequestKey: UUID] = [:]
    /// Attached views and their focus generations.
    private var views: [UUID: UInt64] = [:]
    private var base: (id: UUID, text: String)?

    public init(uri: String, text: String) {
        source = SourceSnapshot(uri: uri, opening: UUID(), revision: 0, text: text)
    }

    /// Supply the host's new text once per committed edit, including undo
    /// and external replacements. Omit the range for a whole replacement.
    @discardableResult
    public func replace(with text: String, editedRange: NSRange? = nil) throws -> SourceSnapshot {
        guard !isClosed else { throw Failure.closed }
        let old = source
        // An NSTextView hands out a bridged string. Reading its UTF-8 costs
        // hundreds of milliseconds per megabyte, for each comparison.
        var text = text
        text.makeContiguousUTF8()
        source = SourceSnapshot(uri: old.uri, opening: old.opening,
                                revision: old.revision + 1, text: text)
        invalidateRequests()
        if serviceState == .ready {
            service?.enqueue(SourceEdit(from: old, to: source, range: editedRange))
        }
        return source
    }

    /// Starts once. The host can keep editing while open is suspended. On
    /// success, reconcile against the exact text that went into open.
    public func start(_ provider: any DocumentService) async throws {
        guard !isClosed else { throw Failure.closed }
        guard serviceState == .offline else { throw Failure.serviceBusy }
        try Task.checkCancellation()
        generation += 1
        let attempt = generation
        let opened = source
        service = provider
        serviceState = .starting
        let task = Task { try await provider.open(opened) }
        openingTask = task
        do {
            try await task.value
            try Task.checkCancellation()
        } catch {
            if attempt == generation { try await stop() }
            throw error
        }
        guard generation == attempt, !isClosed else { throw CancellationError() }
        openingTask = nil
        if opened.revision != source.revision {
            provider.enqueue(SourceEdit(from: opened, to: source))
        }
        serviceState = .ready
    }

    /// Stop accepts concurrent calls. Wait for in-flight open before closing
    /// the binding so a late didClose cannot tear down the next binding.
    public func stop() async throws {
        if let stoppingTask { return try await stoppingTask.value }
        guard let provider = service else { return }
        generation += 1
        invalidateRequests()
        serviceState = .stopping
        let opening = openingTask
        let task = Task { [self] in
            defer {
                openingTask = nil
                stoppingTask = nil
                service = nil
                serviceState = .offline
            }
            if let opening { _ = await opening.result }
            try await provider.close()
        }
        stoppingTask = task
        try await task.value
    }

    /// Close permanently. Open a new session even when reusing the same URI.
    public func close() async throws {
        isClosed = true
        base = nil
        views.removeAll()
        try await stop()
    }

    /// Invalidates the requests of every view. Edits and service stops do
    /// this automatically because all views share the text.
    public func invalidateRequests() { requests.removeAll(keepingCapacity: true) }

    /// A request supersedes only the previous request of its kind. Reject
    /// invalid UTF-16 offsets, including the middle of a surrogate pair.
    /// Requests begun here belong to no view. Prefer `EditorView.begin`
    /// when several views show this session.
    public func begin(_ kind: RequestKind, at offset: Int) -> LanguageRequest? {
        begin(kind, at: offset, view: nil)
    }

    public func accepts(_ request: LanguageRequest) -> Bool {
        guard serviceState == .ready, isCurrent(request.source),
              requests[RequestKey(kind: request.kind, view: request.view)] == request.id else { return false }
        guard let view = request.view else { return true }
        return views[view] == request.focusGeneration
    }

    /// Claim a still-current result once, at the point of acceptance.
    public func consume(_ request: LanguageRequest) -> Bool {
        guard accepts(request) else { return false }
        requests[RequestKey(kind: request.kind, view: request.view)] = nil
        return true
    }

    /// Create a handle for one native view of this source. Each view has its
    /// own selection, focus and requests. All views share text and revision.
    public func makeView() -> EditorView {
        let view = EditorView(session: self)
        if !isClosed { views[view.id] = 0 }
        return view
    }

    func begin(_ kind: RequestKind, at offset: Int, view: UUID?) -> LanguageRequest? {
        let key = RequestKey(kind: kind, view: view)
        requests[key] = nil
        guard !isClosed, serviceState == .ready, offset >= 0 else { return nil }
        var generation: UInt64 = 0
        if let view {
            guard let current = views[view] else { return nil }
            generation = current
        }
        guard source.utf8Range(for: NSRange(location: offset, length: 0)) != nil else { return nil }
        let id = UUID()
        requests[key] = id
        return LanguageRequest(source: source, kind: kind, utf16Offset: offset, id: id,
                               view: view, focusGeneration: generation)
    }

    func invalidateRequests(of view: UUID) {
        for key in requests.keys where key.view == view { requests[key] = nil }
    }

    func viewFocusChanged(_ view: UUID) {
        guard let generation = views[view] else { return }
        views[view] = generation &+ 1
        invalidateRequests(of: view)
    }

    func viewDetached(_ view: UUID) {
        views[view] = nil
        invalidateRequests(of: view)
    }

    func isAttached(_ view: UUID) -> Bool { views[view] != nil }

    public func isCurrent(_ snapshot: SourceSnapshot) -> Bool {
        !isClosed && snapshot.opening == source.opening && snapshot.revision == source.revision
    }

    public func setComparisonBase(_ text: String?) {
        guard !isClosed else { return }
        base = text.map { (UUID(), $0) }
    }

    public func comparison() -> Comparison? {
        guard let base, !isClosed else { return nil }
        return Comparison(source: source, base: base.text, baseID: base.id)
    }

    public func accepts(_ comparison: Comparison) -> Bool {
        isCurrent(comparison.source) && comparison.baseID == base?.id
    }
}
