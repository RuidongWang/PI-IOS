import Foundation

/// Thread-safe, replayable single result, independent of an EventLoop lifetime.
/// Each waiter settles once. Canceling one waiter does not change the shared result.
final class NetworkResult<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Value, Error>?
    private var waiters: [UUID: CheckedContinuation<Value, Error>] = [:]

#if DEBUG
    var waitingCount: Int { lock.withLock { waiters.count } }
#endif

    func wait(cancellable: Bool = true) async throws -> Value {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let result = lock.withLock { () -> Result<Value, Error>? in
                    if cancellable, Task.isCancelled { return .failure(CancellationError()) }
                    if let result { return result }
                    waiters[id] = continuation
                    return nil
                }
                if let result { continuation.resume(with: result) }
            }
        } onCancel: {
            guard cancellable else { return }
            let waiter = lock.withLock { waiters.removeValue(forKey: id) }
            waiter?.resume(throwing: CancellationError())
        }
    }

    func finish(_ result: Result<Value, Error>) {
        let waiters = lock.withLock { () -> [UUID: CheckedContinuation<Value, Error>] in
            guard self.result == nil else { return [:] }
            self.result = result
            let waiters = self.waiters
            self.waiters = [:]
            return waiters
        }
        for waiter in waiters.values { waiter.resume(with: result) }
    }

    func succeed(_ value: Value) { finish(.success(value)) }
    func fail(_ error: Error) { finish(.failure(error)) }
}
