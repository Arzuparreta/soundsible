import Foundation

/// Selects backup continuation tracks from the local synced collection when
/// `dj-plan` fails to seed or returns an exhausted route.
public enum DjBackupRoute {
    /// Collects all comparable identity keys for an item to prevent repeats.
    public static func identityKeys(for item: PlayableItem) -> Set<String> {
        var keys: Set<String> = [item.id]
        if let trackID = item.trackID, !trackID.isEmpty { keys.insert(trackID) }
        if let itemID = item.itemID, !itemID.isEmpty { keys.insert(itemID) }
        if let yt = item.listeningEvidence?.youtubeID, !yt.isEmpty { keys.insert(yt) }
        return keys
    }

    /// Picks up to `limit` playable music tracks prioritizing same-artist matches,
    /// then favourites, then the remaining library tracks.
    public static func select(
        seed: PlayableItem?,
        collectionTracks: [PlayableItem],
        favourites: [PlayableItem],
        excluding: Set<String>,
        limit: Int = 8
    ) -> [PlayableItem] {
        guard limit > 0 else { return [] }
        var blocked = excluding
        if let seed {
            blocked.formUnion(identityKeys(for: seed))
        }

        let seedArtist = normalizedArtist(seed?.artist)
        let favouriteKeys = Set(favourites.flatMap { identityKeys(for: $0) })

        var sameArtist: [PlayableItem] = []
        var favouritePool: [PlayableItem] = []
        var otherPool: [PlayableItem] = []
        var seen = blocked

        for item in collectionTracks {
            guard item.isPlayable, item.kind != "podcast_episode" else { continue }
            let keys = identityKeys(for: item)
            guard keys.isDisjoint(with: seen) else { continue }
            seen.formUnion(keys)

            if !seedArtist.isEmpty && normalizedArtist(item.artist) == seedArtist {
                sameArtist.append(item)
            } else if !keys.isDisjoint(with: favouriteKeys) {
                favouritePool.append(item)
            } else {
                otherPool.append(item)
            }
        }

        let ordered = sameArtist + favouritePool + otherPool
        return Array(ordered.prefix(limit))
    }

    private static func normalizedArtist(_ value: String?) -> String {
        (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
