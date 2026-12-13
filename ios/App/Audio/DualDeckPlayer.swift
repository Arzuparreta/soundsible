import AVFoundation
import Foundation
import os

/// Two decks and a crossfade between them.
///
/// The web player mixes two `<audio>` elements through a Web Audio graph, and
/// the reason Auto Mode misbehaves in a car is not the mixing — it is that the
/// browser's Media Session can only describe one of them, so the metadata that
/// reaches the head unit belongs to whichever element Safari picked. Here the
/// decks are two `AVPlayer`s and *this* code decides the moment the outgoing
/// track stops being the one on the dashboard.
///
/// `AVPlayer.volume` ramped from a task rather than `AVAudioEngine` with sample
/// accurate automation: an `AVAudioEngine` graph would have to decode the stream
/// itself, and over several seconds of crossfade a 60 Hz ramp is not audibly
/// different from a per-sample one.
final class DualDeckPlayer {
    /// The current deck reached its end on its own.
    var onPlaybackEnded: (() -> Void)?
    /// Position moved. Fires a few times a second while playing.
    var onProgress: ((_ positionSec: Double) -> Void)?
    /// The current track could not be played to the end — the server went
    /// away mid-song, or the file is not what it claimed to be.
    var onPlaybackFailed: ((Error?) -> Void)?
    /// The crossfade reached the point where the incoming track is the one that
    /// should be named on the lock screen and in the car.
    var onCrossfadeHandover: (() -> Void)?
    /// The incoming deck could not become audible. The outgoing deck still owns
    /// playback unless it had already reached its natural end.
    var onCrossfadeFailed: ((Error?) -> Void)?

    /// Listening follows playable deck lifetimes independently of UI handover.
    var onListeningSample: ((UUID, Double, Double?, Bool) -> Void)?
    var onListeningEnded: ((UUID, Double?) -> Void)?
    var onListeningFailed: ((UUID) -> Void)?
    var onListeningRetired: ((UUID) -> Void)?

    private var listeningIDs: [UUID?] = [nil, nil]
    var activeListeningID: UUID? { listeningIDs[activeIndex] }
    var isFading: Bool { fade != nil }

    private let players: [AVPlayer]
    private var activeIndex = 0
    // Opaque tokens from AVFoundation, removed in `deinit` — which runs only
    // once nothing else can reach this object, so there is nothing to race.
    private nonisolated(unsafe) var timeObservers: [Any?] = [nil, nil]
    private var observerTasks: [Task<Void, Never>] = []
    private var statusObservations: [NSKeyValueObservation] = []
    private var fade: Task<Void, Never>?
    private var fadeGeneration = 0
    private let log = Logger(subsystem: "com.soundsible.player", category: "decks")

    private var active: AVPlayer { players[activeIndex] }
    private var idle: AVPlayer { players[1 - activeIndex] }

    /// The current deck holds an item that has not failed, so `resume()` has
    /// something to resume.
    var hasPlayableItem: Bool {
        guard let item = active.currentItem else { return false }
        return item.status != .failed
    }

    private var pendingSeek: UUID?

    /// The current deck played its item to the end.
    var hasReachedEnd: Bool { Self.hasEnded(active) }

    var durationSec: Double? { Self.duration(of: active) }

    init() {
        players = [AVPlayer(), AVPlayer()]
        for player in players {
            // The engine already serves what was asked for; letting AVPlayer
            // stall waiting to build a buffer it does not need adds latency to
            // every single tap.
            player.automaticallyWaitsToMinimizeStalling = false
            player.volume = 0
        }
        players[activeIndex].volume = 1
        observeEnds()
        observeTime()
        observeItemStatus()
    }

    // MARK: - Transport

    /// Replace what is playing, with no fade.
    ///
    /// When the idle deck already holds this asset — `preload(asset:)` staged
    /// it while the previous track played — the decks swap and the staged item
    /// plays, with its first bytes already buffered. Building a fresh item
    /// instead threw the preload away and fetched the same file twice.
    func play(asset: AVAsset, startAt positionSec: Double = 0, listeningID: UUID?) {
        // During a fade the other deck may hold an audible occurrence of the
        // same recording. Only a genuine preload can start a fresh occurrence.
        let canUsePreload = !isFading
        cancelFade()
        pendingSeek = nil
        retireListening(at: activeIndex)
        retireListening(at: 1 - activeIndex)
        if canUsePreload, let staged = idle.currentItem,
           staged.status != .failed,
           Self.sameAsset(staged.asset, asset) {
            let outgoing = active
            swapDecks()
            outgoing.pause()
            outgoing.replaceCurrentItem(with: nil)
            outgoing.volume = 0
        } else {
            idle.pause()
            idle.replaceCurrentItem(with: nil)
            idle.volume = 0
            active.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        }
        listeningIDs[activeIndex] = listeningID
        active.volume = 1
        if positionSec > 0 {
            performSeek(to: positionSec, tolerance: .positiveInfinity)
        }
        active.play()
    }

    /// Bring a new track in over `duration` seconds while the current one leaves.
    ///
    /// `handoverAt` is the fraction of the fade at which the incoming track
    /// becomes "the" track for the lock screen and the car. Halfway is the point
    /// where a listener would say the new one is what is playing.
    func crossfade(to asset: AVAsset, duration: TimeInterval, listeningID: UUID?, handoverAt: Double = 0.5) {
        guard duration > 0, !isFading else { return }

        let outgoingIndex = activeIndex
        let incomingIndex = 1 - activeIndex
        let incoming = idle
        let outgoing = active
        retireListening(at: incomingIndex)
        listeningIDs[incomingIndex] = listeningID
        let item: AVPlayerItem
        if let staged = incoming.currentItem, staged.status != .failed, Self.sameAsset(staged.asset, asset) {
            item = staged
        } else {
            item = AVPlayerItem(asset: asset)
            incoming.replaceCurrentItem(with: item)
        }
        incoming.volume = 0
        let generation = fadeGeneration

        fade = Task { [weak self] in
            guard await Self.waitUntilReady(item), !Task.isCancelled else {
                guard !Task.isCancelled, self?.fadeGeneration == generation else { return }
                self?.retireListening(at: incomingIndex)
                incoming.pause()
                incoming.replaceCurrentItem(with: nil)
                incoming.volume = 0
                outgoing.volume = 1
                self?.fade = nil
                self?.onCrossfadeFailed?(item.error)
                return
            }
            incoming.play()
            guard await Self.waitUntilPlaying(incoming), !Task.isCancelled else {
                guard !Task.isCancelled, self?.fadeGeneration == generation else { return }
                self?.retireListening(at: incomingIndex)
                incoming.pause()
                incoming.replaceCurrentItem(with: nil)
                incoming.volume = 0
                outgoing.volume = 1
                self?.fade = nil
                self?.onCrossfadeFailed?(item.error)
                return
            }

            // If preparation lost the whole remaining runway, fading up from an
            // ended deck only prolongs silence. Hand over immediately now that
            // the incoming player is proven audible.
            if Self.hasEnded(outgoing) {
                incoming.volume = 1
                self?.retireListening(at: outgoingIndex, checkNaturalEnd: true)
                self?.swapDecks()
                self?.onCrossfadeHandover?()
                outgoing.pause()
                outgoing.replaceCurrentItem(with: nil)
                outgoing.volume = 0
                self?.fade = nil
                return
            }

            let started = ContinuousClock.now
            var handedOver = false
            let step = Duration.milliseconds(16)

            while !Task.isCancelled {
                let elapsed = Double(
                    (ContinuousClock.now - started) / .milliseconds(1)
                ) / 1000.0
                let progress = min(1.0, elapsed / duration)

                // Equal-power rather than linear: two linear ramps sum to a
                // noticeable dip in loudness through the middle of the fade.
                incoming.volume = Float(sin(progress * .pi / 2))
                outgoing.volume = Float(cos(progress * .pi / 2))

                if !handedOver, progress >= handoverAt {
                    guard incoming.timeControlStatus == .playing, item.status == .readyToPlay else {
                        self?.retireListening(at: incomingIndex)
                        incoming.pause()
                        incoming.replaceCurrentItem(with: nil)
                        incoming.volume = 0
                        outgoing.volume = 1
                        self?.fade = nil
                        self?.onCrossfadeFailed?(item.error)
                        return
                    }
                    handedOver = true
                    self?.swapDecks()
                    self?.onCrossfadeHandover?()
                }
                if progress >= 1.0 { break }
                try? await Task.sleep(for: step)
            }

            guard !Task.isCancelled else { return }
            self?.retireListening(at: outgoingIndex, checkNaturalEnd: true)
            outgoing.pause()
            outgoing.replaceCurrentItem(with: nil)
            outgoing.volume = 0
            incoming.volume = 1
            self?.fade = nil
        }
    }

    func resume() {
        active.play()
    }

    func pause() {
        discardCrossfade()
        active.pause()
    }

    func discardCrossfade() {
        guard fade != nil else { return }
        cancelFade()
        retireListening(at: 1 - activeIndex)
        idle.pause()
        idle.replaceCurrentItem(with: nil)
        idle.volume = 0
        active.volume = 1
    }

    func stop() {
        pendingSeek = nil
        cancelFade()
        for (index, player) in players.enumerated() {
            retireListening(at: index)
            player.pause()
            player.replaceCurrentItem(with: nil)
            player.volume = 0
        }
        players[activeIndex].volume = 1
    }

    func seek(to seconds: Double) {
        performSeek(to: seconds, tolerance: .zero)
    }

    private func performSeek(to seconds: Double, tolerance: CMTime) {
        guard active.currentItem != nil else { return }
        let seek = UUID()
        pendingSeek = seek
        active.seek(
            to: CMTime(seconds: max(0, seconds), preferredTimescale: 600),
            toleranceBefore: tolerance,
            toleranceAfter: tolerance
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.pendingSeek == seek else { return }
                self.pendingSeek = nil
            }
        }
    }

    /// Preload the next track so its first bytes are already in flight.
    func preload(asset: AVAsset?) {
        guard fade == nil else { return }
        guard let asset else {
            if idle.currentItem != nil { idle.replaceCurrentItem(with: nil) }
            return
        }
        if let staged = idle.currentItem, staged.status != .failed, Self.sameAsset(staged.asset, asset) {
            return
        }
        idle.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        idle.volume = 0
    }

    // MARK: - Plumbing

    private func retireListening(at index: Int, checkNaturalEnd: Bool = false) {
        guard let id = listeningIDs[index] else { return }
        let player = players[index]
        // A natural-end notification can still be queued as a fade releases
        // its outgoing item. Check that item's clock before releasing it.
        if checkNaturalEnd, let item = player.currentItem, item.status == .readyToPlay,
           item.duration.isNumeric, item.currentTime().isNumeric,
           CMTimeCompare(item.currentTime(), item.duration) >= 0 {
            onListeningEnded?(id, Self.duration(of: player))
        }
        listeningIDs[index] = nil
        onListeningRetired?(id)
    }

    private static func duration(of player: AVPlayer) -> Double? {
        guard let duration = player.currentItem?.duration, duration.isNumeric else { return nil }
        let seconds = duration.seconds
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }

    private func swapDecks() {
        activeIndex = 1 - activeIndex
    }

    private func cancelFade() {
        fadeGeneration += 1
        fade?.cancel()
        fade = nil
    }

    private static func sameAsset(_ lhs: AVAsset, _ rhs: AVAsset) -> Bool {
        guard let left = lhs as? AVURLAsset, let right = rhs as? AVURLAsset else {
            return lhs === rhs
        }
        return left.url == right.url
    }

    private static func waitUntilReady(_ item: AVPlayerItem) async -> Bool {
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

    private static func waitUntilPlaying(_ player: AVPlayer) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(3)
        while !Task.isCancelled, ContinuousClock.now < deadline {
            if player.timeControlStatus == .playing { return true }
            if player.currentItem?.status == .failed { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    private static func hasEnded(_ player: AVPlayer) -> Bool {
        guard let item = player.currentItem,
              item.duration.isNumeric,
              item.currentTime().isNumeric
        else { return false }
        return item.currentTime().seconds >= item.duration.seconds - 0.05
    }

    private func observeEnds() {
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
                // Only the active deck's end advances the Program.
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

    /// An item that never became playable — the server refused the stream,
    /// went away, or sent something that is not audio — fails through its
    /// `status`, not through `failedToPlayToEndTime`, which only covers a
    /// track that had started. Without this the player sat "playing" in
    /// silence and nothing said why.
    private func observeItemStatus() {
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

    /// KVO delivers on whatever queue changed the value. Built outside the
    /// main actor so the closure carries no isolation for Swift 6 to trap on
    /// (see `NowPlayingPublisher.artwork(for:)`), it only forwards to the main
    /// actor.
    nonisolated private static func observeStatus(
        of player: AVPlayer,
        report: @escaping @MainActor @Sendable () -> Void
    ) -> NSKeyValueObservation {
        player.observe(\.currentItem?.status, options: [.new]) { _, _ in
            Task { @MainActor in report() }
        }
    }

    private func observeTime() {
        for (index, player) in players.enumerated() {
            let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
            timeObservers[index] = player.addPeriodicTimeObserver(
                forInterval: interval,
                queue: .main
            ) { [weak self] _ in
                // The queue is `.main`, so this genuinely is the main actor —
                // `assumeIsolated` states that rather than hopping and losing
                // the ordering the caller relies on.
                MainActor.assumeIsolated {
                    guard let self, player.currentItem != nil else { return }
                    let active = index == self.activeIndex
                    guard !active || self.pendingSeek == nil else { return }
                    // A queued callback can outlive an item. Read the current
                    // item's clock and token together on the main actor.
                    let time = player.currentTime()
                    guard time.isNumeric else { return }
                    if let id = self.listeningIDs[index] {
                        let audible = player.timeControlStatus == .playing && player.volume > 0 && !player.isMuted
                        self.onListeningSample?(id, time.seconds, Self.duration(of: player), audible)
                    }
                    if active { self.onProgress?(time.seconds) }
                }
            }
        }
    }

    deinit {
        fade?.cancel()
        observerTasks.forEach { $0.cancel() }
        for (index, observer) in timeObservers.enumerated() {
            if let observer { players[index].removeTimeObserver(observer) }
        }
    }
}
