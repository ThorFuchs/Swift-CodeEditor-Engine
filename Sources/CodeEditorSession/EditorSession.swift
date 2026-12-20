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
    private var requests: [RequestKind: UUID] = [:]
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
        try await stop()
    }

    public func invalidateRequests() { requests.removeAll(keepingCapacity: true) }

    /// A request supersedes only the previous request of its kind. Reject
    /// invalid UTF-16 offsets, including the middle of a surrogate pair.
    public func begin(_ kind: RequestKind, at offset: Int) -> LanguageRequest? {
        requests[kind] = nil
        guard !isClosed, serviceState == .ready, offset >= 0 else { return nil }
        guard source.utf8Range(for: NSRange(location: offset, length: 0)) != nil else { return nil }
        let id = UUID()
        requests[kind] = id
        return LanguageRequest(source: source, kind: kind, utf16Offset: offset, id: id)
    }

    public func accepts(_ request: LanguageRequest) -> Bool {
        serviceState == .ready && isCurrent(request.source) && requests[request.kind] == request.id
    }

    /// Claim a still-current result once, at the point of acceptance.
    public func consume(_ request: LanguageRequest) -> Bool {
        guard accepts(request) else { return false }
        requests[request.kind] = nil
        return true
    }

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
