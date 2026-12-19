import AVFoundation
import Foundation

// Notification, KVO and periodic-time observation of the two decks.
extension DualDeckPlayer {
    func observeEnds() {
        let task = Task { [weak self] in
            let ended = NotificationCenter.default.notifications(
                named: AVPlayerItem.didPlayToEndTimeNotification
            )
            for await notification in ended {
                guard let self else { return }
                guard let item = notification.object as? AVPlayerItem,
                      let index = self.players.firstIndex(where: { $0.currentItem === item })
                else { continue }
                let player = self.players[index]
                let reachedEnd = !item.duration.isNumeric || Self.hasEnded(player)
                if index == self.activeIndex, self.pendingSeek != nil, !reachedEnd { continue }
                if let id = self.listeningIDs[index], reachedEnd, item.status != .failed {
                    self.onListeningEnded?(id, Self.duration(of: player))
                }
                if index == self.activeIndex { self.onPlaybackEnded?() }
            }
        }
        observerTasks.append(task)

        let failures = Task { [weak self] in
            let failed = NotificationCenter.default.notifications(
                named: AVPlayerItem.failedToPlayToEndTimeNotification
            )
            for await notification in failed {
                guard let self else { return }
                guard let item = notification.object as? AVPlayerItem,
                      let index = self.players.firstIndex(where: { $0.currentItem === item })
                else { continue }
                if let id = self.listeningIDs[index] { self.onListeningFailed?(id) }
                if index == self.activeIndex {
                    let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                    self.onPlaybackFailed?(error)
                }
            }
        }
        observerTasks.append(failures)
    }

    func observeItemStatus() {
        for (index, player) in players.enumerated() {
            statusObservations.append(Self.observeStatus(of: player) { [weak self] in
                guard let self, let item = self.players[index].currentItem,
                      item.status == .failed
                else { return }
                if let id = self.listeningIDs[index] { self.onListeningFailed?(id) }
                if index == self.activeIndex { self.onPlaybackFailed?(item.error) }
            })
        }
    }

    nonisolated static func observeStatus(
        of player: AVPlayer,
        report: @escaping @MainActor @Sendable () -> Void
    ) -> NSKeyValueObservation {
        player.observe(\.currentItem?.status, options: [.new]) { _, _ in
            Task { @MainActor in report() }
        }
    }

    func observeTime() {
        for (index, player) in players.enumerated() {
            let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
            timeObservers[index] = player.addPeriodicTimeObserver(
                forInterval: interval,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, player.currentItem != nil else { return }
                    let active = index == self.activeIndex
                    guard !active || self.pendingSeek == nil else { return }
                    let time = player.currentTime()
                    guard time.isNumeric else { return }
                    if let id = self.listeningIDs[index] {
                        let audible = player.timeControlStatus == .playing
                            && player.volume > 0
                            && self.deckDryGains[index] > 0.01
                            && !player.isMuted
                        self.onListeningSample?(id, time.seconds, Self.duration(of: player), audible)
                    }
                    if active { self.onProgress?(time.seconds) }
                }
            }
        }
    }
}
