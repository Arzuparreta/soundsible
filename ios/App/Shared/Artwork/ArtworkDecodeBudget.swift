import SwiftUI

/// How many artwork images one screen decodes at the same time. A screen
/// creates one and injects it, so a fast scroll through a thousand rows queues
/// decodes behind a few instead of starting them all.
@MainActor
final class ArtworkDecodeBudget {
    static let shared = ArtworkDecodeBudget(limit: 8)

    private let limit: Int
    private var running = 0
    private var waiting: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    /// Waits for a free CPU decode slot, dropping out immediately if the
    /// calling task is cancelled while queued. Returns `true` when acquired
    /// (caller must pair with `release()`).
    func acquire() async -> Bool {
        guard !Task.isCancelled else { return false }
        if running < limit {
            running += 1
            return true
        }
        let id = UUID()
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    waiting.append((id, continuation))
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.cancelWaiter(id)
                }
            }
            if Task.isCancelled {
                release()
                return false
            }
            return true
        } catch {
            return false
        }
    }

    func release() {
        while !waiting.isEmpty {
            let next = waiting.removeFirst()
            next.continuation.resume()
            return
        }
        running = max(0, running - 1)
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        let removed = waiting.remove(at: index)
        removed.continuation.resume(throwing: CancellationError())
    }
}

extension EnvironmentValues {
    @Entry var artworkDecodeBudget: ArtworkDecodeBudget = .shared
}

extension View {
    /// Gives this screen its own decode budget, shared by all its artwork.
    func artworkDecodeBudget(_ budget: ArtworkDecodeBudget) -> some View {
        environment(\.artworkDecodeBudget, budget)
    }
}
