import AVFoundation
import Foundation
import SoundsibleContract
import SoundsibleCore

/// Loads the Program's current occurrence onto the decks, fetching media
/// access when a stream needs it, and reacts to what the decks report back.
@MainActor
final class DeckDriver: PlaybackCollaborator {
    weak var playerRef: PlaybackController?

    /// Fetching media access before the current track can start.
    private var mediaTransition: Task<Void, Never>?

    var isTransitioning: Bool { mediaTransition != nil }

    func cancelTransition() {
        mediaTransition?.cancel()
        mediaTransition = nil
    }

    // MARK: - Track Change

    func startCurrent(from requestedStart: Double? = nil, autoPause: Bool = false) {
        let player = self.player
        player.podcast.beginItem()
        cancelTransition()
        guard let occurrence = player.queue.currentOccurrence else { player.stop(); return }
        let item = occurrence.item
        player.listening.keepRetry(for: occurrence.id)
        let renew = player.retryMediaAccess && player.current?.id == item.id && !player.offline.isAvailableOffline(item)
        player.retryMediaAccess = false
        let startSec = requestedStart ?? player.podcast.resumePosition(for: item) ?? 0
        player.current = item
        player.dj.waiting = false
        if player.dj.isActive {
            player.dj.session.currentQueueID = occurrence.queueID
            player.dj.seams.resetTransition()
            player.dj.seams.forgetRefinedTransition()
            player.dj.route.refillWhenNeeded()
        }
        player.autoplay.waiting = false
        player.autoplay.refillWhenNeeded()
        player.durationSec = item.durationSec.map(Double.init)
        player.positionSec = startSec
        player.playbackError = nil

        guard !renew, let asset = player.media.asset(for: item) else {
            player.decks.stop()
            player.isPlaying = false
            player.crossfader.reset()
            player.system.publishNowPlaying(for: item)
            player.system.refreshCommandAvailability()
            guard let client = player.client, let station = player.connection, player.media.path(for: item) != nil else {
                player.playbackError = "This track is unavailable."
                player.presence.publishState()
                return
            }
            mediaTransition = Task { [weak self] in
                if renew { await client.forgetMediaAccess(using: station) }
                let access = try? await client.mediaAccess()
                guard let self, let player = self.playerRef, !Task.isCancelled, player.connection == station,
                      player.queue.currentOccurrence?.id == occurrence.id else { return }
                self.mediaTransition = nil
                guard let access else {
                    player.playbackError = "Could not reach the station to play this track."
                    player.retryMediaAccess = renew
                    player.presence.publishState()
                    return
                }
                player.media.update(access)
                guard let asset = player.media.asset(for: item) else {
                    player.playbackError = "This track is unavailable."
                    player.presence.publishState()
                    return
                }
                self.playCurrent(occurrence, asset: asset, from: player.positionSec, autoPause: autoPause)
            }
            return
        }
        playCurrent(occurrence, asset: asset, from: startSec, autoPause: autoPause)
    }

    private func playCurrent(
        _ occurrence: QueueOccurrence,
        asset: AVAsset,
        from startSec: Double,
        autoPause: Bool = false
    ) {
        let player = self.player
        let item = occurrence.item
        let isEpisode = item.kind == "podcast_episode"
        player.isPlaying = !autoPause
        if !autoPause { player.system.activateSession() }

        let run = player.listening.makeRun(for: occurrence, asset: asset)
        player.listening.clearRetry()
        player.crossfader.reset()
        let speed = Float(isEpisode ? player.preferences.podcastSpeed : player.preferences.musicSpeed)
        player.decks.setPlaybackRate(speed, isPodcast: isEpisode)
        player.decks.play(
            asset: asset,
            startAt: startSec,
            listeningID: run?.id,
            loudnessLinearGain: player.loudness.linearGain(for: item),
            isPodcast: isEpisode
        )
        if autoPause {
            player.decks.pause()
        }
        player.listening.register(run)
        player.system.publishNowPlaying(for: item)

        if let trackID = player.offline.heldTrackID(for: item) { player.offline.markPlayed(trackID) }
        player.system.refreshCommandAvailability()
        preloadUpNext()
        player.presence.publishState()
        player.radio.refillWhenNeeded()
        player.loudness.requestLookahead()
        if player.dj.isActive {
            player.dj.seams.syncWorkRunway()
            player.dj.seams.refineUpcomingTransitionIfNeeded()
            player.dj.route.refillWhenNeeded()
        }
    }

    func preloadUpNext() {
        let player = self.player
        guard !player.decks.isFading else { return }
        let next = player.repeatMode == .one ? nil : player.queue.upNext
        player.decks.preload(
            asset: next.flatMap(player.media.asset(for:)),
            loudnessLinearGain: next.map { player.loudness.linearGain(for: $0) } ?? 1.0,
            isPodcast: next?.kind == "podcast_episode"
        )
    }

    // MARK: - Deck Events

    func wire(_ decks: DualDeckPlayer) {
        decks.onProgress = { [weak self] position in
            self?.progressed(to: position)
        }
        decks.onPlaybackEnded = { [weak self] in
            self?.ended()
        }
        decks.onPlaybackFailed = { [weak self] error in
            guard let player = self?.playerRef else { return }
            let detail = error.map { PlaybackController.playbackFailureCode($0) } ?? "no reason given"
            Log.playback.error("Playback of \(player.current?.id ?? "?", privacy: .public) failed: \(detail, privacy: .public)")
            player.playbackError = "This track could not be played."
            player.retryMediaAccess = player.current.map { !player.offline.isAvailableOffline($0) } ?? false
            player.pause()
        }
    }

    private func progressed(to position: Double) {
        guard let player = playerRef else { return }
        player.positionSec = position
        if player.durationSec == nil || player.isPodcast, let duration = player.decks.durationSec {
            player.durationSec = duration
        }
        player.podcast.progressed(to: position)
        if player.isPlaying { player.presence.publishIfStale() }

        if player.dj.isActive {
            player.dj.seams.triggerMixIfNeeded(at: position)
        } else if player.crossfadeSeconds > 0,
                  let duration = player.durationSec,
                  duration - position <= player.crossfadeSeconds,
                  player.queue.upNext != nil,
                  player.isPlaying {
            player.crossfader.beginCrossfadeToNext()
        }
    }

    private func ended() {
        guard let player = playerRef else { return }
        if player.crossfader.absorbOutgoingEnd() { return }
        player.podcast.playbackEnded()
        if player.sleepTimer.endOfTrack {
            player.sleepTimer.cancel()
            player.pause()
            return
        }
        if player.dj.isActive, let ended = player.current {
            player.dj.session.recordHeard(ended)
        }
        guard player.queue.advanceAfterPlaybackEnded() != nil else {
            player.pause()
            player.radio.refillWhenNeeded()
            player.autoplay.refillWhenNeeded()
            player.radio.waiting = player.radio.isPlanning
            player.autoplay.waiting = player.autoplay.isPlanning
            if player.dj.isActive {
                player.dj.waiting = true
                player.dj.route.refillAfterEnded()
            }
            return
        }
        startCurrent()
    }
}
