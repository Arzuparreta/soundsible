import SwiftUI

/// How many artwork images one screen decodes at the same time. A screen
/// creates one and injects it, so a fast scroll through a thousand rows queues
/// decodes behind a few instead of starting them all.
@MainActor
final class ArtworkDecodeBudget {
    static let shared = ArtworkDecodeBudget(limit: 4)

    private let limit: Int
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    /// Waits for a free slot; pair every call with `release()`.
    func acquire() async {
        if running < limit {
            running += 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        if waiting.isEmpty {
            running = max(0, running - 1)
        } else {
            waiting.removeFirst().resume()
        }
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
