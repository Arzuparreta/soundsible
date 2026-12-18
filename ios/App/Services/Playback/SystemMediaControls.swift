import Foundation
import SoundsibleContract
import SoundsibleCore

/// The system's side of playback: the audio session, the Now Playing card and
/// the remote commands of the lock screen, headphones and car screens.
@MainActor
final class SystemMediaControls: PlaybackCollaborator {
    weak var playerRef: PlaybackController?

    let session = AudioSessionController()
    let nowPlaying = NowPlayingPublisher()
    let commands = RemoteCommandBridge()
    /// Playback paused for an interruption and may resume when it ends.
    private var pausedByInterruption = false

    func activateSession() {
        session.activate()
    }

    func deactivateSession() {
        session.deactivate()
    }

    /// The listener resumed, so an interruption ending later must not.
    func forgetInterruption() {
        pausedByInterruption = false
    }

    func publishNowPlaying(for item: PlayableItem) {
        let player = self.player
        guard let artworkService = player.artworkService else { return }
        let artworkURL = item.artworkURL.flatMap { artworkService.url(for: $0, tier: .hero) }
            ?? item.artworkURL.flatMap { player.connection?.resolve($0) }
        nowPlaying.publish(
            item: item,
            durationSec: player.durationSec,
            positionSec: player.positionSec,
            rate: player.isPlaying ? player.effectivePlaybackSpeed : 0,
            artworkURL: artworkURL,
            artworkService: artworkService
        )
    }

    func publishProgress() {
        let player = self.player
        nowPlaying.updatePlaybackProgress(
            positionSec: player.positionSec,
            rate: player.isPlaying ? player.effectivePlaybackSpeed : 0
        )
    }

    func refreshCommandAvailability() {
        let player = self.player
        commands.updateAvailability(
            hasNext: player.queue.upNext != nil,
            hasPrevious: player.queue.count > 1,
            isPodcast: player.isPodcast
        )
    }

    func clearNowPlaying() {
        nowPlaying.clear()
    }

    // MARK: - Wiring

    func wire() {
        session.onInterruptionBegan = { [weak self] in
            guard let self, let player = self.playerRef, player.isPlaying else { return }
            self.pausedByInterruption = true
            player.pause()
        }
        session.onInterruptionEnded = { [weak self] shouldResume in
            guard let self, let player = self.playerRef, self.pausedByInterruption else { return }
            self.pausedByInterruption = false
            if shouldResume { player.resume() }
        }
        session.onRouteGone = { [weak self] in
            self?.playerRef?.pause()
        }
        commands.connect(
            RemoteCommandBridge.Handlers(
                play: { [weak self] in self?.playerRef?.resume() },
                pause: { [weak self] in self?.playerRef?.pause() },
                toggle: { [weak self] in self?.playerRef?.toggle() },
                next: { [weak self] in self?.playerRef?.next() },
                previous: { [weak self] in self?.playerRef?.previous() },
                seek: { [weak self] position in self?.playerRef?.seek(to: position) },
                skipForward: { [weak self] interval in
                    self?.playerRef?.podcast.skip(by: interval)
                },
                skipBackward: { [weak self] interval in
                    self?.playerRef?.podcast.skip(by: -interval)
                }
            )
        )
    }
}
