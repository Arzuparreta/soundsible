import AVFoundation
import Foundation
import SoundsibleContract
import SoundsibleCore

/// Turns a playable item into something the decks can open: its download when
/// one is held, otherwise a signed stream URL from the station's media access.
@MainActor
final class MediaResolver {
    private let offline: OfflineStore
    private(set) var access: MediaAccess?
    var client: SoundsibleClient?

    init(offline: OfflineStore) {
        self.offline = offline
    }

    /// Adopts fresh media access and hands it to the offline store as well.
    func update(_ access: MediaAccess?) {
        self.access = access
        offline.updateMediaAccess(access)
    }

    /// Drops the access this resolver holds without touching the offline store.
    func forgetAccess() {
        access = nil
    }

    func asset(for item: PlayableItem) -> AVAsset? {
        if let trackID = offline.heldTrackID(for: item), let local = offline.localURL(for: trackID) {
            Log.playback.info("\(item.id, privacy: .public) plays from its download")
            return AVURLAsset(url: local)
        }
        guard let path = path(for: item), let url = access?.url(for: path) else { return nil }
        return AVURLAsset(url: url)
    }

    func path(for item: PlayableItem) -> MediaPath? {
        item.streamURL.flatMap { $0.hasPrefix(MediaAccess.prefix) ? $0 : nil }
            ?? item.radioRef.map { MediaAccess.prefix + $0 }
    }

    /// Finds a streamable equivalent for a row that has neither a media path nor a download.
    func resolve(_ item: PlayableItem) async -> PlayableItem {
        guard path(for: item) == nil,
              !offline.isAvailableOffline(item),
              let client else {
            return item
        }
        if let vid = item.listeningEvidence?.youtubeID {
            if let page = try? await client.searchPage(vid, mode: .youtubeVideo),
               let resolved = page.sections.flatMap(\.cards).compactMap(\.playbackItem).first {
                return resolved
            }
        }
        let query = [item.title, item.artist].filter { !$0.isEmpty }.joined(separator: " ")
        if !query.isEmpty,
           let page = try? await client.searchPage(query, mode: .music),
           let resolved = page.sections.flatMap(\.cards).compactMap(\.playbackItem).first {
            return resolved
        }
        return item
    }

    func resolve(_ items: [PlayableItem]) async -> [PlayableItem] {
        guard items.contains(where: { path(for: $0) == nil && !offline.isAvailableOffline($0) }) else {
            return items
        }
        var output = items
        for i in output.indices where path(for: output[i]) == nil && !offline.isAvailableOffline(output[i]) {
            output[i] = await resolve(output[i])
        }
        return output
    }
}
