import Foundation

/// At most one operation in flight per scope, for writes that must not
/// overlap and reads that must wait for the write before them.
@MainActor
@Observable
final class ScopedTask {
    private(set) var scope: AccountScope?
    @ObservationIgnored private var completion: Task<Void, Never>?

    func isRunning(in scope: AccountScope?) -> Bool {
        scope != nil && self.scope == scope
    }

    /// Waits until the operation running in `scope`, if any, has finished.
    func settle(in scope: AccountScope) async {
        guard self.scope == scope, let completion else { return }
        await completion.value
    }

    /// Runs `operation` unless one already runs in `scope`, which throws
    /// `CancellationError`. With `finishesIfCallerCancels` the operation
    /// completes even when the caller's task is cancelled.
    func run<Value: Sendable>(
        in scope: AccountScope,
        finishesIfCallerCancels: Bool = false,
        _ operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        guard self.scope != scope else { throw CancellationError() }
        let task = Task { try await operation() }
        self.scope = scope
        completion = Task { _ = await task.result }
        defer {
            if self.scope == scope {
                self.scope = nil
                completion = nil
            }
        }
        if finishesIfCallerCancels {
            return try await task.value
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }
}
