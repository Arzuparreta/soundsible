import AVFoundation
import Foundation
import os
import SoundsibleContract
import SoundsibleCore

/// Two decks supporting gapless preloading, equal-power crossfading, pitch-preserved
/// variable playback rates, ReplayGain 2.0 leveling, and DJ transition curves/effects.
final class DualDeckPlayer {
    /// The current deck reached its end on its own.
    var onPlaybackEnded: (() -> Void)?
    /// Position moved. Fires periodically while playing and on handover.
    var onProgress: ((_ positionSec: Double) -> Void)?
    /// The current track could not be played to the end.
    var onPlaybackFailed: ((Error?) -> Void)?
    /// The transition reached the point where the incoming track owns Now Playing / car metadata.
    var onCrossfadeHandover: (() -> Void)?
    /// The fade finished tearing down the outgoing deck; safe to preload the next track.
    var onCrossfadeFinished: (() -> Void)?
    /// The incoming deck could not become audible.
    var onCrossfadeFailed: ((Error?) -> Void)?

    /// Listening follows playable deck lifetimes independently of UI handover (`I43`).
    var onListeningSample: ((UUID, Double, Double?, Bool) -> Void)?
    var onListeningEnded: ((UUID, Double?) -> Void)?
    var onListeningFailed: ((UUID) -> Void)?
    var onListeningRetired: ((UUID) -> Void)?

    private var listeningIDs: [UUID?] = [nil, nil]
    var activeListeningID: UUID? { listeningIDs[activeIndex] }
    var isFading: Bool { fade != nil }
    var activeDeckProcessor: DeckAudioProcessor { processors[activeIndex] }
    var idleDeckProcessor: DeckAudioProcessor { processors[1 - activeIndex] }

    private let players: [AVPlayer]
    private let processors: [DeckAudioProcessor]
    private var activeIndex = 0
    private nonisolated(unsafe) var timeObservers: [Any?] = [nil, nil]
    private var observerTasks: [Task<Void, Never>] = []
    private var statusObservations: [NSKeyValueObservation] = []
    private var tapTasks: [Task<Void, Never>?] = [nil, nil]
    private var fade: Task<Void, Never>?
    private var rateReturnTask: Task<Void, Never>?
    private var fadeGeneration = 0

    private var desiredRate: Float = 1.0
    private var isPodcastPitchMode = false
    private var loudnessGains: [Double] = [1.0, 1.0]
    private var deckDryGains: [Double] = [1.0, 1.0]

    private var active: AVPlayer { players[activeIndex] }
    private var idle: AVPlayer { players[1 - activeIndex] }

    var hasPlayableItem: Bool {
        guard let item = active.currentItem else { return false }
        return item.status != .failed
    }

    private var pendingSeek: UUID?
    var hasReachedEnd: Bool { Self.hasEnded(active) }
    var durationSec: Double? { Self.duration(of: active) }

    init() {
        players = [AVPlayer(), AVPlayer()]
        processors = [DeckAudioProcessor(), DeckAudioProcessor()]
        for player in players {
            player.automaticallyWaitsToMinimizeStalling = false
            player.volume = 0
        }
        players[activeIndex].volume = 1
        observeEnds()
        observeTime()
        observeItemStatus()
    }

    // MARK: - Transport & Audio Processing

    func setPlaybackRate(_ rate: Float, isPodcast: Bool) {
        let clamped = max(0.5, min(3.0, rate.isFinite ? rate : 1.0))
        desiredRate = clamped
        isPodcastPitchMode = isPodcast
        let algorithm: AVAudioTimePitchAlgorithm = isPodcast ? .timeDomain : .spectral
        for player in players {
            player.currentItem?.audioTimePitchAlgorithm = algorithm
        }
        if !isFading && active.timeControlStatus == .playing {
            active.rate = clamped
        }
    }

    func setActiveLoudnessLinearGain(_ gain: Double) {
        loudnessGains[activeIndex] = gain
        processors[activeIndex].setLoudnessLinearGain(gain)
    }

    func setIdleLoudnessLinearGain(_ gain: Double) {
        loudnessGains[1 - activeIndex] = gain
        processors[1 - activeIndex].setLoudnessLinearGain(gain)
    }

    /// Replace what is playing, with no fade.
    func play(
        asset: AVAsset,
        startAt positionSec: Double = 0,
        listeningID: UUID?,
        loudnessLinearGain: Double = 1.0,
        isPodcast: Bool = false
    ) {
        let canUsePreload = !isFading
        cancelFade()
        cancelRateReturn()
        pendingSeek = nil
        isPodcastPitchMode = isPodcast
        retireListening(at: activeIndex)
        retireListening(at: 1 - activeIndex)
        processors[0].resetMixEffects()
        processors[1].resetMixEffects()
        deckDryGains = [1.0, 1.0]

        if canUsePreload, let staged = idle.currentItem,
           staged.status != .failed,
           Self.sameAsset(staged.asset, asset) {
            let outgoing = active
            let outgoingIndex = activeIndex
            swapDecks()
            outgoing.pause()
            outgoing.replaceCurrentItem(with: nil)
            outgoing.volume = 0
            tapTasks[outgoingIndex]?.cancel()
            tapTasks[outgoingIndex] = nil
            staged.audioTimePitchAlgorithm = isPodcast ? .timeDomain : .spectral
            if staged.audioMix == nil {
                attachTap(to: staged, deckIndex: activeIndex)
            }
        } else {
            let idleIndex = 1 - activeIndex
            idle.pause()
            idle.replaceCurrentItem(with: nil)
            idle.volume = 0
            tapTasks[idleIndex]?.cancel()
            tapTasks[idleIndex] = nil
            let item = AVPlayerItem(asset: asset)
            item.audioTimePitchAlgorithm = isPodcast ? .timeDomain : .spectral
            active.replaceCurrentItem(with: item)
            attachTap(to: item, deckIndex: activeIndex)
        }

        listeningIDs[activeIndex] = listeningID
        loudnessGains[activeIndex] = loudnessLinearGain
        processors[activeIndex].setLoudnessLinearGain(loudnessLinearGain)
        active.volume = 1
        if positionSec > 0 {
            performSeek(to: positionSec, tolerance: .positiveInfinity)
        }
        playAtDesiredRate(active)
    }

    /// Bring a new track in over `duration` seconds while the current one leaves.
    func crossfade(
        to asset: AVAsset,
        duration: TimeInterval,
        listeningID: UUID?,
        incomingLoudnessLinearGain: Double = 1.0,
        handoverAt: Double = 0.5
    ) {
        let fallbackPlan = DjResolvedPlan(
            technique: .longBlend,
            outCueSec: 0,
            inCueSec: 0,
            overlapSec: duration,
            rate: 1.0,
            phaseToleranceSec: 0.005,
            echoDelaySec: nil,
            outRate: 1.0,
            rampStartSec: 0,
            rampEndSec: 0
        )
        runTransition(
            to: asset,
            plan: fallbackPlan,
            listeningID: listeningID,
            incomingLoudnessLinearGain: incomingLoudnessLinearGain,
            handoverAt: handoverAt
        )
    }

    func djMix(
        to asset: AVAsset,
        plan: DjResolvedPlan,
        listeningID: UUID?,
        incomingLoudnessLinearGain: Double = 1.0
    ) {
        runTransition(
            to: asset,
            plan: plan,
            listeningID: listeningID,
            incomingLoudnessLinearGain: incomingLoudnessLinearGain,
            handoverAt: 0.5
        )
    }

    private func runTransition(
        to asset: AVAsset,
        plan: DjResolvedPlan,
        listeningID: UUID?,
        incomingLoudnessLinearGain: Double,
        handoverAt: Double
    ) {
        guard plan.overlapSec > 0, !isFading else { return }
        cancelRateReturn()

        let outgoingIndex = activeIndex
        let incomingIndex = 1 - activeIndex
        let outgoing = active
        let incoming = idle
        let duration = plan.overlapSec

        retireListening(at: incomingIndex)
        listeningIDs[incomingIndex] = listeningID
        loudnessGains[incomingIndex] = incomingLoudnessLinearGain
        processors[incomingIndex].setLoudnessLinearGain(incomingLoudnessLinearGain)

        let item: AVPlayerItem
        if let staged = incoming.currentItem, staged.status != .failed, Self.sameAsset(staged.asset, asset) {
            item = staged
        } else {
            item = AVPlayerItem(asset: asset)
            incoming.replaceCurrentItem(with: item)
        }
        item.audioTimePitchAlgorithm = .spectral
        if item.audioMix == nil {
            attachTap(to: item, deckIndex: incomingIndex)
        }
        if item.audioMix != nil {
            incoming.volume = 1
            processors[incomingIndex].updateMixParameters(
                dryGain: 0,
                lowDb: DjMixCurve.neutralLowDb,
                filterHz: DjMixCurve.neutralFilterHz,
                echoDelaySeconds: 0.0,
                echoWet: 0.0,
                mixActive: true
            )
        } else {
            incoming.volume = 0
        }
        deckDryGains[incomingIndex] = 0
        let generation = fadeGeneration

        fade = Task { [weak self] in
            guard await Self.waitUntilReady(item), !Task.isCancelled else {
                self?.abortTransition(incoming: incoming, outgoing: outgoing, incomingIndex: incomingIndex, generation: generation, error: item.error)
                return
            }

            if plan.inCueSec > 0.01 {
                await Self.seekPlayer(incoming, to: CMTime(seconds: plan.inCueSec, preferredTimescale: 600), tolerance: .zero)
                guard !Task.isCancelled else { return }
            }

            if item.audioMix != nil {
                incoming.volume = 1
                self?.processors[incomingIndex].updateMixParameters(
                    dryGain: 0,
                    lowDb: DjMixCurve.neutralLowDb,
                    filterHz: DjMixCurve.neutralFilterHz,
                    echoDelaySeconds: 0.0,
                    echoWet: 0.0,
                    mixActive: true
                )
            } else {
                incoming.volume = 0
            }

            let inMixSpeed = Float(max(0.5, min(2.0, plan.inSpeed)))
            incoming.playImmediately(atRate: inMixSpeed)
            guard await Self.waitUntilPlaying(incoming), !Task.isCancelled else {
                self?.abortTransition(incoming: incoming, outgoing: outgoing, incomingIndex: incomingIndex, generation: generation, error: item.error)
                return
            }

            if Self.hasEnded(outgoing) {
                incoming.volume = 1
                self?.processors[incomingIndex].resetMixEffects()
                self?.processors[outgoingIndex].resetMixEffects()
                self?.deckDryGains = [1.0, 1.0]
                self?.retireListening(at: outgoingIndex, checkNaturalEnd: true)
                self?.swapDecks()
                if let pos = Self.numericSeconds(of: incoming) { self?.onProgress?(pos) }
                self?.onCrossfadeHandover?()
                outgoing.pause()
                outgoing.replaceCurrentItem(with: nil)
                outgoing.volume = 0
                self?.fade = nil
                self?.scheduleRateReturnIfNeeded(plan: plan, on: incoming, deckIndex: incomingIndex)
                self?.onCrossfadeFinished?()
                return
            }

            let started = ContinuousClock.now
            var handedOver = false
            let step = Duration.milliseconds(16)
            let echoDelay = plan.echoDelaySec ?? 0

            while !Task.isCancelled {
                let elapsed = Double((ContinuousClock.now - started) / .milliseconds(1)) / 1000.0
                let progress = min(1.0, elapsed / duration)
                let curve = DjMixCurve.sample(progress: progress, technique: plan.technique)

                let outHasTap = outgoing.currentItem?.audioMix != nil
                let inHasTap = incoming.currentItem?.audioMix != nil
                outgoing.volume = outHasTap ? 1 : Float(curve.outGain)
                incoming.volume = inHasTap ? 1 : Float(curve.inGain)
                self?.deckDryGains[outgoingIndex] = curve.outGain
                self?.deckDryGains[incomingIndex] = curve.inGain

                self?.processors[outgoingIndex].updateMixParameters(
                    dryGain: outHasTap ? curve.outGain : 1.0,
                    lowDb: curve.outLowDb,
                    filterHz: curve.outFilterHz,
                    echoDelaySeconds: echoDelay,
                    echoWet: curve.outEchoWet,
                    mixActive: true
                )
                self?.processors[incomingIndex].updateMixParameters(
                    dryGain: inHasTap ? curve.inGain : 1.0,
                    lowDb: curve.inLowDb,
                    filterHz: curve.inFilterHz,
                    echoDelaySeconds: 0.0,
                    echoWet: 0.0,
                    mixActive: true
                )

                if !handedOver, progress >= handoverAt {
                    guard incoming.timeControlStatus == .playing, item.status == .readyToPlay else {
                        self?.abortTransition(incoming: incoming, outgoing: outgoing, incomingIndex: incomingIndex, generation: generation, error: item.error)
                        return
                    }
                    handedOver = true
                    self?.swapDecks()
                    if let pos = Self.numericSeconds(of: incoming) { self?.onProgress?(pos) }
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
            self?.tapTasks[outgoingIndex]?.cancel()
            self?.tapTasks[outgoingIndex] = nil
            self?.processors[outgoingIndex].resetMixEffects()
            self?.processors[incomingIndex].resetMixEffects()
            self?.deckDryGains = [1.0, 1.0]
            incoming.volume = 1
            self?.fade = nil
            self?.scheduleRateReturnIfNeeded(plan: plan, on: incoming, deckIndex: incomingIndex)
            self?.onCrossfadeFinished?()
        }
    }

    private func abortTransition(
        incoming: AVPlayer,
        outgoing: AVPlayer,
        incomingIndex: Int,
        generation: Int,
        error: Error?
    ) {
        guard !Task.isCancelled, fadeGeneration == generation else { return }
        let outgoingIndex = 1 - incomingIndex
        retireListening(at: incomingIndex)
        incoming.pause()
        incoming.replaceCurrentItem(with: nil)
        incoming.volume = 0
        tapTasks[incomingIndex]?.cancel()
        tapTasks[incomingIndex] = nil
        processors[incomingIndex].resetMixEffects()
        processors[outgoingIndex].resetMixEffects()
        deckDryGains = [1.0, 1.0]
        outgoing.volume = 1
        fade = nil
        onCrossfadeFailed?(error)
    }

    private func scheduleRateReturnIfNeeded(plan: DjResolvedPlan, on player: AVPlayer, deckIndex: Int) {
        let startRate = plan.inSpeed
        let targetRate = Double(desiredRate)
        guard abs(startRate - targetRate) > 1e-4,
              let mediaPos = Self.numericSeconds(of: player) else {
            player.rate = desiredRate
            return
        }
        let curve = DjRateReturn(startRate: startRate, targetRate: targetRate, startMediaSec: mediaPos)
        rateReturnTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.activeIndex == deckIndex, let now = Self.numericSeconds(of: player) else { break }
                let nextRate = Float(curve.rate(atMediaSec: now, quantized: false))
                if player.timeControlStatus == .playing {
                    player.rate = nextRate
                }
                if curve.isFinished(atMediaSec: now) { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            if !Task.isCancelled {
                self?.rateReturnTask = nil
            }
        }
    }

    func resume() {
        playAtDesiredRate(active)
    }

    func pause() {
        discardCrossfade()
        cancelRateReturn()
        active.pause()
    }

    func discardCrossfade() {
        guard fade != nil else { return }
        cancelFade()
        let idleIndex = 1 - activeIndex
        retireListening(at: idleIndex)
        idle.pause()
        idle.replaceCurrentItem(with: nil)
        idle.volume = 0
        tapTasks[idleIndex]?.cancel()
        tapTasks[idleIndex] = nil
        processors[0].resetMixEffects()
        processors[1].resetMixEffects()
        deckDryGains = [1.0, 1.0]
        active.volume = 1
    }

    func stop() {
        pendingSeek = nil
        cancelFade()
        cancelRateReturn()
        for (index, player) in players.enumerated() {
            retireListening(at: index)
            player.pause()
            player.replaceCurrentItem(with: nil)
            player.volume = 0
            tapTasks[index]?.cancel()
            tapTasks[index] = nil
            processors[index].resetMixEffects()
        }
        deckDryGains = [1.0, 1.0]
        players[activeIndex].volume = 1
    }

    func seek(to seconds: Double) {
        performSeek(to: seconds, tolerance: .zero)
    }

    private func performSeek(to seconds: Double, tolerance: CMTime) {
        guard active.currentItem != nil else { return }
        let seek = UUID()
        pendingSeek = seek
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        Self.seekPlayer(active, to: target, tolerance: tolerance) { [weak self] in
            guard let self, self.pendingSeek == seek else { return }
            self.pendingSeek = nil
        }
    }

    func preload(asset: AVAsset?, loudnessLinearGain: Double = 1.0, isPodcast: Bool = false) {
        guard fade == nil else { return }
        let idleIndex = 1 - activeIndex
        guard let asset else {
            if idle.currentItem != nil {
                idle.replaceCurrentItem(with: nil)
                tapTasks[idleIndex]?.cancel()
                tapTasks[idleIndex] = nil
            }
            return
        }
        loudnessGains[idleIndex] = loudnessLinearGain
        processors[idleIndex].setLoudnessLinearGain(loudnessLinearGain)
        if let staged = idle.currentItem, staged.status != .failed, Self.sameAsset(staged.asset, asset) {
            staged.audioTimePitchAlgorithm = isPodcast ? .timeDomain : .spectral
            return
        }
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = isPodcast ? .timeDomain : .spectral
        idle.replaceCurrentItem(with: item)
        idle.volume = 0
        attachTap(to: item, deckIndex: idleIndex)
    }

    // MARK: - Plumbing

    private func playAtDesiredRate(_ player: AVPlayer) {
        if abs(desiredRate - 1.0) > 1e-4 {
            player.playImmediately(atRate: desiredRate)
        } else {
            player.play()
        }
    }

    private func attachTap(to item: AVPlayerItem, deckIndex: Int) {
        tapTasks[deckIndex]?.cancel()
        let processor = processors[deckIndex]
        tapTasks[deckIndex] = Task { [weak item] in
            guard let asset = item?.asset else { return }
            guard let tracks = try? await asset.loadTracks(withMediaType: .audio),
                  let first = tracks.first,
                  !Task.isCancelled,
                  let item else {
                return
            }
            item.audioMix = processor.makeAudioMix(for: first)
        }
    }

    private func retireListening(at index: Int, checkNaturalEnd: Bool = false) {
        guard let id = listeningIDs[index] else { return }
        let player = players[index]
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

    private static func numericSeconds(of player: AVPlayer) -> Double? {
        let time = player.currentTime()
        guard time.isNumeric, time.seconds.isFinite else { return nil }
        return max(0, time.seconds)
    }

    private func swapDecks() {
        activeIndex = 1 - activeIndex
    }

    private func cancelFade() {
        fadeGeneration += 1
        fade?.cancel()
        fade = nil
    }

    private func cancelRateReturn() {
        rateReturnTask?.cancel()
        rateReturnTask = nil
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

    /// Invokes `AVPlayer.seek` outside MainActor isolation so off-main completion callbacks
    /// never trigger Swift 6 `_dispatch_assert_queue_fail`.
    nonisolated private static func seekPlayer(
        _ player: AVPlayer,
        to target: CMTime,
        tolerance: CMTime,
        onMainFinished: @escaping @MainActor @Sendable () -> Void
    ) {
        player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance) { _ in
            Task { @MainActor in onMainFinished() }
        }
    }

    nonisolated private static func seekPlayer(_ player: AVPlayer, to target: CMTime, tolerance: CMTime) async {
        await withCheckedContinuation { continuation in
            player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance) { _ in
                continuation.resume()
            }
        }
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

    deinit {
        fade?.cancel()
        rateReturnTask?.cancel()
        tapTasks.forEach { $0?.cancel() }
        observerTasks.forEach { $0.cancel() }
        for (index, observer) in timeObservers.enumerated() {
            if let observer { players[index].removeTimeObserver(observer) }
        }
    }
}
