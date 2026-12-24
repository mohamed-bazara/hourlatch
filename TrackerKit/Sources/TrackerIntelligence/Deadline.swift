import Foundation

/// Waiting for a task with a time limit.
enum Deadline {
    /// Returns the task's value, or throws `timeoutError` after `timeout`.
    ///
    /// Unlike a task group, this returns as soon as the time is up – it does not wait for the task
    /// to honour cancellation. On timeout or caller cancellation the task is cancelled.
    static func value<T: Sendable>(
        of task: Task<T, Error>,
        timeout: Duration,
        timeoutError: @autoclosure @escaping @Sendable () -> Error
    ) async throws -> T {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                let gate = ResumeGate(continuation)
                let timer = Task.detached {
                    try? await Task.sleep(for: timeout)
                    if gate.resume(with: .failure(timeoutError())) {
                        task.cancel()
                    }
                }
                Task.detached {
                    let result = await task.result
                    gate.resume(with: result)
                    timer.cancel()
                }
            }
        } onCancel: {
            task.cancel()
        }
    }
}

/// Resumes a continuation exactly once, whoever comes first.
private final class ResumeGate<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    /// Returns true if this call resumed the continuation.
    @discardableResult
    func resume(with result: Result<T, Error>) -> Bool {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(with: result)
        return continuation != nil
    }
}
