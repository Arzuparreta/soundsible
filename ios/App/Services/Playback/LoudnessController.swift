import Foundation
import SoundsibleContract
import SoundsibleCore

extension PlayerModel {
    func setVolumeLevelingEnabled(_ enabled: Bool) {
        guard volumeLevelingEnabled != enabled else { return }
        volumeLevelingEnabled = enabled
        applyCurrentLoudnessGain()
        preloadUpNext()
    }

    func loudnessLinearGain(for item: PlayableItem) -> Double {
        let contextItems = queue.entries.filter { $0.lane == .context }.map(\.item)
        let albums = Set(contextItems.map(\.album).filter { !$0.isEmpty })
        let isAlbumContext = albums.count == 1
            && !item.album.isEmpty
            && albums.contains(item.album)
            && !isShuffled
            && radioSeed == nil
            && !djSession.isActive
        let siblings = isAlbumContext ? contextItems.map(\.loudnessReading) : []
        return LoudnessPolicy.levelFor(
            item.loudnessReading,
            enabled: volumeLevelingEnabled && !isPodcast,
            shuffle: isShuffled || radioSeed != nil || djSession.isActive,
            siblings: siblings,
            contextKind: isAlbumContext ? "album" : nil,
            contextId: isAlbumContext ? item.album : nil
        )
    }

    func applyCurrentLoudnessGain() {
        let currentGain = current.map { loudnessLinearGain(for: $0) } ?? 1.0
        decks.setActiveLoudnessLinearGain(currentGain)
        if let next = queue.upNext {
            decks.setIdleLoudnessLinearGain(loudnessLinearGain(for: next))
        }
    }

    func requestLookaheadLoudness() {
        guard volumeLevelingEnabled, let client, let station = connection else { return }
        let missing = queue.upcoming.prefix(5).compactMap { occurrence -> String? in
            let item = occurrence.item
            guard item.kind != "podcast_episode", item.loudnessLufs == nil,
                  let id = item.trackID else {
                return nil
            }
            return requestedLoudnessIDs.contains(id) ? nil : id
        }
        guard !missing.isEmpty else { return }
        for id in missing { requestedLoudnessIDs.insert(id) }
        loudnessRequestTask?.cancel()
        loudnessRequestTask = Task { [weak self] in
            guard self != nil else { return }
            _ = try? await client.requestLoudness(trackIDs: Array(missing), using: station)
        }
    }
}
