import Foundation

/// Stops playback after a number of minutes, or when the current track ends.
@MainActor
@Observable
final class SleepTimer {
    private(set) var remainingSec: Int?
    private(set) var endOfTrack = false
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Pauses playback once the time runs out.
    @ObservationIgnored var onExpire: (() -> Void)?

    func start(minutes: Int) {
        cancel()
        remainingSec = max(60, minutes * 60)
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                guard let remaining = self.remainingSec else { return }
                if remaining <= 1 {
                    self.remainingSec = nil
                    self.task = nil
                    self.onExpire?()
                    return
                }
                self.remainingSec = remaining - 1
            }
        }
    }

    func stopAtEndOfTrack() {
        cancel()
        endOfTrack = true
    }

    func cancel() {
        task?.cancel()
        task = nil
        remainingSec = nil
        endOfTrack = false
    }
}
