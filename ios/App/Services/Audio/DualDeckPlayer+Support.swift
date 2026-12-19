import AVFoundation
import Foundation

// Stateless helpers over `AVPlayer` shared by the deck player's extensions.
extension DualDeckPlayer {
    static func duration(of player: AVPlayer) -> Double? {
        guard let duration = player.currentItem?.duration, duration.isNumeric else { return nil }
        let seconds = duration.seconds
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }

    static func numericSeconds(of player: AVPlayer) -> Double? {
        let time = player.currentTime()
        guard time.isNumeric, time.seconds.isFinite else { return nil }
        return max(0, time.seconds)
    }

    static func sameAsset(_ lhs: AVAsset, _ rhs: AVAsset) -> Bool {
        guard let left = lhs as? AVURLAsset, let right = rhs as? AVURLAsset else {
            return lhs === rhs
        }
        return left.url == right.url
    }

    static func waitUntilReady(_ item: AVPlayerItem) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(8)
        while !Task.isCancelled, ContinuousClock.now < deadline {
            switch item.status {
            case .readyToPlay:
                return true
            case .failed:
                return false
            case .unknown:
                try? await Task.sleep(for: .milliseconds(50))
            @unknown default:
                return false
            }
        }
        return false
    }

    static func waitUntilPlaying(_ player: AVPlayer) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(3)
        while !Task.isCancelled, ContinuousClock.now < deadline {
            if player.timeControlStatus == .playing { return true }
            if player.currentItem?.status == .failed { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    static func hasEnded(_ player: AVPlayer) -> Bool {
        guard let item = player.currentItem,
              item.duration.isNumeric,
              item.currentTime().isNumeric
        else { return false }
        return item.currentTime().seconds >= item.duration.seconds - 0.05
    }

    /// Invokes `AVPlayer.seek` outside MainActor isolation so off-main completion callbacks
    /// never trigger Swift 6 `_dispatch_assert_queue_fail`.
    nonisolated static func seekPlayer(
        _ player: AVPlayer,
        to target: CMTime,
        tolerance: CMTime,
        onMainFinished: @escaping @MainActor @Sendable () -> Void
    ) {
        player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance) { _ in
            Task { @MainActor in onMainFinished() }
        }
    }

    nonisolated static func seekPlayer(_ player: AVPlayer, to target: CMTime, tolerance: CMTime) async {
        await withCheckedContinuation { continuation in
            player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance) { _ in
                continuation.resume()
            }
        }
    }
}
