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

    var listeningIDs: [UUID?] = [nil, nil]
    var activeListeningID: UUID? { listeningIDs[activeIndex] }
    var isFading: Bool { fade != nil }
    var activeDeckProcessor: DeckAudioProcessor { processors[activeIndex] }
    var idleDeckProcessor: DeckAudioProcessor { processors[1 - activeIndex] }

    let players: [AVPlayer]
    let processors: [DeckAudioProcessor]
    var activeIndex = 0
    nonisolated(unsafe) var timeObservers: [Any?] = [nil, nil]
    var observerTasks: [Task<Void, Never>] = []
    var statusObservations: [NSKeyValueObservation] = []
    var tapTasks: [Task<Void, Never>?] = [nil, nil]
    var fade: Task<Void, Never>?
    var rateReturnTask: Task<Void, Never>?
    var fadeGeneration = 0

    var desiredRate: Float = 1.0
    var isPodcastPitchMode = false
    var loudnessGains: [Double] = [1.0, 1.0]
    var deckDryGains: [Double] = [1.0, 1.0]

    var active: AVPlayer { players[activeIndex] }
    var idle: AVPlayer { players[1 - activeIndex] }

    var hasPlayableItem: Bool {
        guard let item = active.currentItem else { return false }
        return item.status != .failed
    }

    var pendingSeek: UUID?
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

    func performSeek(to seconds: Double, tolerance: CMTime) {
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

    func playAtDesiredRate(_ player: AVPlayer) {
        if abs(desiredRate - 1.0) > 1e-4 {
            player.playImmediately(atRate: desiredRate)
        } else {
            player.play()
        }
    }

    func attachTap(to item: AVPlayerItem, deckIndex: Int) {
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

    func retireListening(at index: Int, checkNaturalEnd: Bool = false) {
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

    func swapDecks() {
        activeIndex = 1 - activeIndex
    }

    func cancelFade() {
        fadeGeneration += 1
        fade?.cancel()
        fade = nil
    }

    func cancelRateReturn() {
        rateReturnTask?.cancel()
        rateReturnTask = nil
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
