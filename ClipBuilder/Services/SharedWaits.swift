import Foundation

/// Several callers waiting for the same work. One that is cancelled stops
/// waiting at once; the work itself is given up only when nobody waits any more.
@MainActor final class SharedWaits<Value: Sendable> {
    /// By work. No entry: somebody started it on purpose, so it is never given up.
    private var waiters: [UUID: Set<UUID>] = [:]
    private var continuations: [UUID: CheckedContinuation<Value, Error>] = [:]

    /// The app started this work only for those who wait.
    func open(_ work: UUID) { waiters[work] = [] }
    func close(_ work: UUID) { waiters[work] = nil }

    func wait(for task: Task<Value, Error>, of work: UUID, giveUp: @escaping @MainActor () -> Void) async throws -> Value {
        let waiter = UUID()
        waiters[work]?.insert(waiter)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                continuations[waiter] = continuation
                Task {
                    let result = await task.result
                    waiters[work]?.remove(waiter)
                    continuations.removeValue(forKey: waiter)?.resume(with: result)
                }
            }
        } onCancel: {
            Task { @MainActor in self.leave(work, waiter: waiter, giveUp: giveUp) }
        }
    }

    private func leave(_ work: UUID, waiter: UUID, giveUp: () -> Void) {
        guard continuations[waiter] != nil else { return }
        if waiters[work] != nil {
            waiters[work]?.remove(waiter)
            // The last one is answered by the work as it stops.
            if waiters[work]?.isEmpty == true { return giveUp() }
        }
        continuations.removeValue(forKey: waiter)?.resume(throwing: CancellationError())
    }
}
