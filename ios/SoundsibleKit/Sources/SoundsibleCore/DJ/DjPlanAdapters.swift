import Foundation
import SoundsibleContract

public extension PlayableItem {
    /// Wire representation for station DJ planning requests.
    var djSourceTrack: DjSourceTrackInput {
        let fallbackDuration = durationSec.map(Double.init)
        return DjSourceTrackInput(
            id: trackID ?? itemID ?? id,
            trackId: trackID,
            youtubeId: listeningEvidence?.youtubeID,
            itemId: itemID,
            title: title,
            artist: artist,
            album: album.isEmpty ? nil : album,
            duration: fallbackDuration,
            cover: artworkURL,
            source: trackID != nil ? "local" : "catalog"
        )
    }
}

public extension DjRouteEntry {
    var routeOccurrenceInput: DjRouteOccurrenceInput {
        DjRouteOccurrenceInput(
            id: item.trackID ?? item.itemID ?? item.id,
            trackId: item.trackID,
            youtubeId: item.listeningEvidence?.youtubeID,
            itemId: item.itemID,
            title: item.title,
            artist: item.artist,
            album: item.album.isEmpty ? nil : item.album,
            duration: item.durationSec.map(Double.init),
            source: item.trackID != nil ? "local" : "catalog",
            queueId: queueID,
            routeKind: kind.rawValue
        )
    }
}

public extension DjRouteItem {
    func playbackItem(collection: SyncCollection? = nil) -> PlayableItem? {
        DjPlanAdapters.makePlayableItem(
            id: id,
            trackId: trackId,
            itemId: itemId,
            youtubeId: youtubeId,
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            cover: cover,
            loudnessLufs: loudnessLufs,
            loudnessPeakDbtp: loudnessPeakDbtp,
            externalIds: externalIds,
            playable: playable,
            collection: collection
        )
    }
}

public extension DjPlacementItem {
    func playbackItem(collection: SyncCollection? = nil) -> PlayableItem? {
        DjPlanAdapters.makePlayableItem(
            id: id,
            trackId: trackId,
            itemId: itemId,
            youtubeId: youtubeId,
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            cover: cover,
            loudnessLufs: loudnessLufs,
            loudnessPeakDbtp: loudnessPeakDbtp,
            externalIds: externalIds,
            playable: playable,
            collection: collection
        )
    }
}

public extension DjRepairItem {
    func playbackItem(collection: SyncCollection? = nil) -> PlayableItem? {
        DjPlanAdapters.makePlayableItem(
            id: id,
            trackId: trackId,
            itemId: itemId,
            youtubeId: youtubeId,
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            cover: cover,
            loudnessLufs: loudnessLufs,
            loudnessPeakDbtp: loudnessPeakDbtp,
            externalIds: externalIds,
            playable: playable,
            collection: collection
        )
    }
}

public extension ListeningPlanItem {
    func playbackItem(collection: SyncCollection?) -> PlayableItem? {
        DjPlanAdapters.makePlayableItem(
            id: id,
            trackId: trackId,
            itemId: itemId,
            youtubeId: youtubeId,
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            cover: cover,
            loudnessLufs: loudnessLufs,
            loudnessPeakDbtp: loudnessPeakDbtp,
            externalIds: externalIds,
            playable: playable,
            collection: collection
        )
    }
}

private enum DjPlanAdapters {
    static func makePlayableItem(
        id: String,
        trackId: String?,
        itemId: String?,
        youtubeId: String?,
        title: String,
        artist: String,
        album: String?,
        duration: Double?,
        cover: String?,
        loudnessLufs: Double?,
        loudnessPeakDbtp: Double?,
        externalIds: [String: JSONValue?]?,
        playable: Playable?,
        collection: SyncCollection?
    ) -> PlayableItem? {
        if let song = collection?.song(sourceID: id)
            ?? trackId.flatMap({ collection?.song(sourceID: $0) })
            ?? itemId.flatMap({ collection?.song(sourceID: $0) }),
           let synced = collection?.playable(song) {
            return synced
        }
        guard let playable else { return nil }
        let nonNilExternals: [String: JSONValue]? = externalIds.map { raw in
            var compacted: [String: JSONValue] = [:]
            for (k, v) in raw {
                if let v { compacted[k] = v }
            }
            return compacted
        }
        let card = Card(
            ref: playable.ref,
            title: title,
            subtitle: artist,
            artwork: cover ?? "\(MediaAccess.prefix)\(playable.ref)/artwork",
            playable: playable,
            actions: [.play],
            catalog: CatalogCardDetails(
                id: id,
                artist: artist,
                album: album,
                trackId: trackId,
                itemId: itemId ?? playable.itemId,
                externalIds: nonNilExternals
            )
        )
        guard let base = card.playbackItem else { return nil }
        let evidence = ListeningEvidence(
            youtubeID: base.listeningEvidence?.youtubeID ?? youtubeId,
            deezerID: base.listeningEvidence?.deezerID,
            deezerArtistID: base.listeningEvidence?.deezerArtistID,
            isrc: base.listeningEvidence?.isrc,
            mbid: base.listeningEvidence?.mbid,
            podcastFeedID: base.listeningEvidence?.podcastFeedID,
            podcastEpisodeID: base.listeningEvidence?.podcastEpisodeID
        )
        let resolvedDuration = base.durationSec ?? duration.flatMap { Int(exactly: $0.rounded(.towardZero)) }
        return PlayableItem(
            id: base.id,
            kind: base.kind,
            trackID: base.trackID,
            itemID: base.itemID,
            title: base.title,
            subtitle: base.subtitle,
            artist: base.artist,
            album: base.album,
            albumArtist: base.albumArtist,
            durationSec: resolvedDuration,
            artworkURL: base.artworkURL,
            streamURL: base.streamURL,
            collectionKeys: base.collectionKeys,
            loudnessLufs: loudnessLufs,
            loudnessPeakDbtp: loudnessPeakDbtp,
            podcastProgressKeys: base.podcastProgressKeys,
            listeningEvidence: evidence,
            trackShareCapsule: base.trackShareCapsule,
            isBrowsable: base.isBrowsable,
            isPlayable: base.isPlayable
        )
    }
}
