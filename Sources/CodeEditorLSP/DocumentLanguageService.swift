// SPDX-License-Identifier: Apache-2.0
#if LSP
import CodeEditorSession
import Observation

/// Keep one instance for the opening's lifetime. Each view task can lease
/// its provider again without losing the source or racing a previous close.
@MainActor @Observable
public final class DocumentLanguageService {
    public enum Status: Equatable {
        case syntaxOnly
        case connecting
        case connected(String)
        case unavailable
    }

    public private(set) var status = Status.syntaxOnly
    public private(set) var binding: LanguageBinding?
    private let route: LanguageRoute?
    private let session: EditorSession
    @ObservationIgnored private var lifetime: Task<Void, Never>?

    public init(session: EditorSession, route: LanguageRoute?) {
        self.session = session
        self.route = route
    }

    /// Use from a cancellable view task. A disconnected server leaves the
    /// editor available with its original lexical grammar.
    public func run() async {
        guard let route, let name = route.providerName else { return }
        let previous = lifetime
        previous?.cancel()
        let task = Task {
            await previous?.value
            guard !Task.isCancelled, !session.isClosed else { return }
            status = .connecting
            do {
                try await route.withBinding(to: session) { active in
                    binding = active
                    status = .connected(name)
                    await active.waitForDisconnect()
                    binding = nil
                }
            } catch {
                binding = nil
            }
            status = Task.isCancelled || session.isClosed ? .syntaxOnly : .unavailable
        }
        lifetime = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: { task.cancel() }
    }
}
#endif
