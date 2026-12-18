import Foundation
import SoundsibleContract
import SoundsibleCore

extension PlayerModel {
    /// Persist the account verified for this pairing so offline podcasts resume accurately.
    func setPodcastProgressAccount(_ accountID: String?) {
        guard let connection, let podcastPairingKey else { return }
        let owner = accountID.map { account in
            CredentialHash.accountOwner(baseURL: connection.baseURL, accountID: account)
        }
        if podcastProgressOwner != owner {
            if podcastProgressOwner != nil { stop() }
            configureAutoplay(supported: false)
        }
        podcastProgressOwner = owner
        UserDefaults.standard.set(owner, forKey: podcastPairingKey)
    }

    func skipPodcast(by seconds: Double) {
        guard isPodcast else { return }
        seek(to: positionSec + seconds)
    }

    func skipPodcastBack() {
        skipPodcast(by: -preferences.podcastSkipBackSec)
    }

    func skipPodcastForward() {
        skipPodcast(by: preferences.podcastSkipForwardSec)
    }

    func updatePodcastSkipPreferences(back: Double, forward: Double) {
        preferences.podcastSkipBackSec = max(5, min(90, back))
        preferences.podcastSkipForwardSec = max(5, min(90, forward))
        commands.updateSkipIntervals(
            back: preferences.podcastSkipBackSec,
            forward: preferences.podcastSkipForwardSec
        )
    }

    func checkpointPodcastProgress(completed: Bool = false) {
        guard isPodcast, let item = current, let owner = podcastProgressOwner,
              completed || (hasPodcastProgress && !podcastFinished) else { return }
        let position = completed ? (durationSec ?? positionSec) : positionSec
        podcastProgress.save(item, owner: owner, position: position, duration: durationSec ?? 0, completed: completed)
        lastPodcastCheckpoint = .now
    }

    func flushPodcastProgress() {
        checkpointPodcastProgress()
    }
}
