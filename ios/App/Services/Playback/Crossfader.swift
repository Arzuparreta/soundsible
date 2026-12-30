import AVFoundation
import Foundation
import SoundsibleContract
import SoundsibleCore

/// Overlaps the end of one track with the start of the next, for a plain
/// crossfade and for a DJ mix, and settles the queue once the decks hand over.
@MainActor
final class Crossfader: PlaybackCollaborator {
    weak var playerRef: PlaybackController?

    /// The occurrence the incoming deck is playing.
    private(set) var pending: UUID?
    private(set) var isCrossfading = false
    /// The outgoing track ended before the handover arrived.
    private var outgoingEnded = false

    func reset() {
        pending = nil
        isCrossfading = false
        outgoingEnded = false
    }

    /// The outgoing deck finished while a transition is in flight: the
    /// handover advances the queue, so the ordinary end-of-track path must not.
    func absorbOutgoingEnd() -> Bool {
        guard isCrossfading, pending != nil else { return false }
        outgoingEnded = true
        return true
    }

    func beginCrossfadeToNext() {
        let player = self.player
        guard player.repeatMode != .one, !isCrossfading, !player.decks.isFading, !player.isPodcast,
              let next = player.queue.nextOccurrence, next.item.kind != "podcast_episode",
              let asset = player.media.asset(for: next.item) else {
            return
        }
        begin(next)
        let run = player.listening.makeRun(for: next, asset: asset)
        player.listening.register(run)
        player.decks.crossfade(
            to: asset,
            duration: player.crossfadeSeconds,
            listeningID: run?.id,
            incomingLoudnessLinearGain: player.loudness.linearGain(for: next.item)
        )
    }

    func beginDjMix(to incoming: QueueOccurrence, asset: AVAsset, plan: DjResolvedPlan) {
        let player = self.player
        begin(incoming)
        player.dj.session.transitionPhase = .mixing
        let run = player.listening.makeRun(for: incoming, asset: asset)
        player.listening.register(run)
        player.decks.djMix(
            to: asset,
            plan: plan,
            listeningID: run?.id,
            incomingLoudnessLinearGain: player.loudness.linearGain(for: incoming.item)
        )
    }

    /// A queue edit moved or removed the track the incoming deck is preparing.
    func discardIfStale() {
        let player = self.player
        guard let pending, player.repeatMode == .one || pending != player.queue.nextOccurrence?.id else { return }
        player.decks.discardCrossfade()
        self.pending = nil
        isCrossfading = false
        if player.dj.isActive { player.dj.seams.resetTransition() }
        if outgoingEnded {
            outgoingEnded = false
            if player.queue.advanceAfterPlaybackEnded() != nil {
                player.startCurrent()
            } else {
                player.pause()
            }
        }
    }

    private func begin(_ incoming: QueueOccurrence) {
        isCrossfading = true
        pending = incoming.id
        outgoingEnded = false
    }

    // MARK: - Deck Events

    func wire(_ decks: DualDeckPlayer) {
        decks.onCrossfadeHandover = { [weak self] in self?.handOver() }
        decks.onCrossfadeFinished = { [weak self] in
            guard let player = self?.playerRef else { return }
            player.preloadUpNext()
            if player.dj.isActive {
                player.dj.seams.syncWorkRunway()
                player.dj.seams.refineUpcomingTransitionIfNeeded()
            }
        }
        decks.onCrossfadeFailed = { [weak self] error in self?.fail(error) }
    }

    private func handOver() {
        guard let pending, let player = playerRef else { return }
        if player.dj.isActive, let previous = player.current {
            player.dj.session.recordHeard(previous)
        }
        guard player.queue.nextOccurrence?.id == pending,
              let item = player.queue.skipForward() else {
            self.pending = nil
            isCrossfading = false
            player.dj.seams.resetTransition()
            return
        }
        reset()
        player.current = item
        if player.dj.isActive {
            player.dj.session.currentQueueID = player.queue.currentOccurrence?.queueID
            player.dj.seams.resetTransition()
        }
        player.durationSec = player.decks.durationSec ?? item.durationSec.map(Double.init)
        player.loudness.applyCurrentGain()
        player.publishNowPlaying(for: item)
        player.refreshCommandAvailability()
        if let trackID = player.offline.heldTrackID(for: item) { player.offline.markPlayed(trackID) }
        player.presence.publishState()
        player.radio.refillWhenNeeded()
        player.autoplay.refillWhenNeeded()
        if player.dj.isActive { player.dj.route.refillWhenNeeded() }
        player.loudness.requestLookahead()
    }

    private func fail(_ error: Error?) {
        guard let player = playerRef else { return }
        let detail = error.map { PlaybackController.playbackFailureCode($0) } ?? "incoming deck did not become playable"
        Log.playback.error("Crossfade preparation failed: \(detail, privacy: .public)")
        pending = nil
        isCrossfading = false
        if player.dj.isActive { player.dj.seams.resetTransition() }
        if outgoingEnded {
            outgoingEnded = false
            guard player.queue.skipForward() != nil else {
                player.pause()
                return
            }
            player.startCurrent()
        }
    }
}
