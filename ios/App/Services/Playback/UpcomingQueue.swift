import Foundation
import SoundsibleContract
import SoundsibleCore

/// Edits what plays after the current track: requests, the rest of the
/// context, and the order of everything upcoming.
@MainActor
final class UpcomingQueue: PlaybackCollaborator {
    weak var playerRef: PlaybackController?

    /// Queues an item after the current track, or at the end of the requests.
    func request(_ item: PlayableItem, playNext: Bool) {
        let player = self.player
        guard item.isPlayable else { return }
        if player.dj.isActive {
            let beforeID = playNext ? player.dj.nextRouteQueueID : nil
            Task { [weak self] in
                guard let player = self?.playerRef else { return }
                let resolved = await player.media.resolve(item)
                do {
                    try await player.dj.route.place(tracks: [resolved], beforeQueueID: beforeID)
                } catch {
                    Log.dj.error("DJ route placement failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            return
        }
        if player.queue.isEmpty {
            player.play(items: [item], startingAt: 0)
            return
        }
        if playNext {
            player.queue.playNext([item])
        } else {
            player.queue.addRequests([item])
        }
        player.queueDidChange()
    }

    func clearRequests() {
        player.queue.clearRequests()
        player.queueDidChange()
    }

    func removeContext() {
        player.queue.removeContext()
        player.queueDidChange()
    }

    func remove(_ id: UUID) {
        guard player.queue.removeUpcoming(id) else { return }
        player.queueDidChange()
    }

    func play(_ id: UUID) {
        let player = self.player
        guard player.queue.playUpcoming(id) else { return }
        player.pendingPagePlayback = nil
        player.radio.waiting = false
        player.startCurrent()
    }

    @discardableResult
    func move(_ id: UUID, before beforeID: UUID?) -> Bool {
        guard player.queue.moveUpcoming(id, before: beforeID) else { return false }
        player.queueDidChange()
        return true
    }

    func swap(_ first: UUID, _ second: UUID) {
        guard player.queue.swapUpcoming(first, second) else { return }
        player.queueDidChange()
    }
}
