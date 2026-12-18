import Foundation
import SoundsibleContract
import SoundsibleCore

/// Where each podcast episode was left, saved for the account verified for
/// this pairing so an offline episode resumes accurately.
@MainActor
@Observable
final class PodcastProgressTracker: PlaybackCollaborator {
    @ObservationIgnored weak var playerRef: PlaybackController?

    private let progress = PodcastProgressStore()
    /// The account whose progress is kept, hashed with the station.
    private(set) var owner: String?
    @ObservationIgnored private var pairingKey: String?
    @ObservationIgnored private var lastCheckpoint: ContinuousClock.Instant = .now
    @ObservationIgnored private var hasProgress = false
    private(set) var finished = false
    /// A seek to the very end, which must not count as finishing the episode.
    @ObservationIgnored private var endSeekPosition: Double?

    func attach(to connection: ServerConnection) {
        let key = PreferenceKeys.podcastOwner(fingerprint: CredentialHash.owner(for: connection))
        pairingKey = key
        owner = UserDefaults.standard.string(forKey: key)
    }

    func rotate(to updated: ServerConnection) {
        let newKey = PreferenceKeys.podcastOwner(fingerprint: CredentialHash.owner(for: updated))
        if let pairingKey, pairingKey != newKey, let owner {
            UserDefaults.standard.set(owner, forKey: newKey)
        }
        pairingKey = newKey
    }

    func detach() {
        owner = nil
        pairingKey = nil
    }

    /// Persist the account verified for this pairing so offline podcasts resume accurately.
    func setAccount(_ accountID: String?) {
        let player = self.player
        guard let connection = player.connection, let pairingKey else { return }
        let next = accountID.map { account in
            CredentialHash.accountOwner(baseURL: connection.baseURL, accountID: account)
        }
        if owner != next {
            if owner != nil { player.stop() }
            player.autoplay.configure(supported: false)
        }
        owner = next
        UserDefaults.standard.set(next, forKey: pairingKey)
    }

    func resumePosition(for item: PlayableItem) -> Double? {
        owner.map { progress.position(for: item, owner: $0) }
    }

    /// A new item is about to start: save the one leaving first.
    func beginItem() {
        checkpoint()
        reset()
        lastCheckpoint = .now
    }

    func reset() {
        hasProgress = false
        finished = false
        endSeekPosition = nil
    }

    /// Bounds a seek inside the episode and returns the position to seek to.
    func prepareSeek(to target: Double) -> Double? {
        let duration = player.durationSec
        guard let bounded = PodcastPolicy.progressPosition(max(0, target), duration: duration ?? 0) else {
            return nil
        }
        finished = false
        endSeekPosition = duration.flatMap { $0 > 0 && bounded >= $0 ? bounded : nil }
        hasProgress = true
        return bounded
    }

    func progressed(to position: Double) {
        let player = self.player
        if let target = endSeekPosition, position > target + 0.05 {
            endSeekPosition = nil
        }
        if player.isPodcast, player.isPlaying, position > 0, endSeekPosition == nil {
            hasProgress = true
            if lastCheckpoint.duration(to: .now) >= .seconds(PodcastPolicy.checkpointSeconds) {
                checkpoint()
            }
        }
    }

    func playbackEnded() {
        guard player.isPodcast else { return }
        finished = endSeekPosition == nil
        if finished { checkpoint(completed: true) }
    }

    func checkpoint(completed: Bool = false) {
        let player = self.player
        guard player.isPodcast, let item = player.current, let owner,
              completed || (hasProgress && !finished) else { return }
        let duration = player.durationSec
        let position = completed ? (duration ?? player.positionSec) : player.positionSec
        progress.save(item, owner: owner, position: position, duration: duration ?? 0, completed: completed)
        lastCheckpoint = .now
    }

    func flush() {
        checkpoint()
    }

    // MARK: - Skipping

    func skip(by seconds: Double) {
        let player = self.player
        guard player.isPodcast else { return }
        player.seek(to: player.positionSec + seconds)
    }

    func skipBack() {
        skip(by: -player.preferences.podcastSkipBackSec)
    }

    func skipForward() {
        skip(by: player.preferences.podcastSkipForwardSec)
    }

    func updateSkipPreferences(back: Double, forward: Double) {
        let preferences = player.preferences
        preferences.podcastSkipBackSec = max(5, min(90, back))
        preferences.podcastSkipForwardSec = max(5, min(90, forward))
        player.system.commands.updateSkipIntervals(
            back: preferences.podcastSkipBackSec,
            forward: preferences.podcastSkipForwardSec
        )
    }
}
