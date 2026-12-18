import Foundation
import SoundsibleContract
import SoundsibleCore

/// ReplayGain 2.0 volume levelling: the gain each deck plays at, and the
/// loudness analysis requested ahead of the tracks that lack it.
@MainActor
@Observable
final class LoudnessController: PlaybackCollaborator {
    @ObservationIgnored weak var playerRef: PlaybackController?

    private(set) var isEnabled = false
    @ObservationIgnored private var requestTask: Task<Void, Never>?
    @ObservationIgnored private var requestedIDs: Set<String> = []

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        applyCurrentGain()
        player.preloadUpNext()
    }

    func linearGain(for item: PlayableItem) -> Double {
        let player = self.player
        let generated = player.isShuffled || player.radio.seed != nil || player.dj.isActive
        let contextItems = player.queue.entries.filter { $0.lane == .context }.map(\.item)
        let albums = Set(contextItems.map(\.album).filter { !$0.isEmpty })
        let isAlbumContext = albums.count == 1
            && !item.album.isEmpty
            && albums.contains(item.album)
            && !generated
        let siblings = isAlbumContext ? contextItems.map(\.loudnessReading) : []
        return LoudnessPolicy.levelFor(
            item.loudnessReading,
            enabled: isEnabled && !player.isPodcast,
            shuffle: generated,
            siblings: siblings,
            contextKind: isAlbumContext ? "album" : nil,
            contextId: isAlbumContext ? item.album : nil
        )
    }

    func applyCurrentGain() {
        let player = self.player
        let currentGain = player.current.map { linearGain(for: $0) } ?? 1.0
        player.decks.setActiveLoudnessLinearGain(currentGain)
        if let next = player.queue.upNext {
            player.decks.setIdleLoudnessLinearGain(linearGain(for: next))
        }
    }

    func requestLookahead() {
        let player = self.player
        guard isEnabled, let client = player.client, let station = player.connection else { return }
        let missing = player.queue.upcoming.prefix(5).compactMap { occurrence -> String? in
            let item = occurrence.item
            guard item.kind != "podcast_episode", item.loudnessLufs == nil,
                  let id = item.trackID else {
                return nil
            }
            return requestedIDs.contains(id) ? nil : id
        }
        guard !missing.isEmpty else { return }
        for id in missing { requestedIDs.insert(id) }
        requestTask?.cancel()
        requestTask = Task { [weak self] in
            guard self != nil else { return }
            _ = try? await client.requestLoudness(trackIDs: Array(missing), using: station)
        }
    }
}
