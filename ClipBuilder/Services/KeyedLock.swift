import Foundation

/// One holder per key across every job of the app, so two jobs that need the
/// same paid thing buy it once. Waiting stays cancellable.
actor KeyedLock {
    private var waiters: [String: [(id: UUID, continuation: CheckedContinuation<Void, Error>)]] = [:]

    func acquire(_ key: String) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            if waiters[key] == nil { waiters[key] = []; return }
            try await withCheckedThrowingContinuation { continuation in
                waiters[key, default: []].append((id, continuation))
            }
        } onCancel: { Task { await self.cancel(id, key: key) } }
    }

    func release(_ key: String) {
        guard var queued = waiters[key], !queued.isEmpty else { waiters[key] = nil; return }
        let next = queued.removeFirst()
        waiters[key] = queued
        next.continuation.resume()
    }

    private func cancel(_ id: UUID, key: String) {
        guard let index = waiters[key]?.firstIndex(where: { $0.id == id }),
              let waiter = waiters[key]?.remove(at: index) else { return }
        waiter.continuation.resume(throwing: CancellationError())
    }
}
