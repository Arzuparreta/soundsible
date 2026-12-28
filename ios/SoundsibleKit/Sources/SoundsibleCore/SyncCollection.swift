import Foundation
import SoundsibleContract

/// One versioned snapshot drives the collection screens and preserves exact
/// playlist membership and ordering when the station is unreachable.
public struct SyncCollection: Sendable {
    private let document: SyncDocument
    private let byRef: [Ref: CollectionSong]
    private let byItem: [String: CollectionSong]
    private let filesByID: [String: CollectionSong]
    private let libraryGroups: [Ref: SyncLibraryGroup]
    private let byFileRef: [Ref: CollectionSong]
    private let savedByItem: [String: SavedSong]
    private let itemsByKey: [String: Set<String>]
    private let bySource: [String: CollectionSong]

    public init(_ document: SyncDocument) {
        self.document = document
        byRef = Dictionary(document.items.compactMap { song in song.ref.map { ($0, song) } }, uniquingKeysWith: { first, _ in first })
        byItem = Dictionary(document.items.map { ($0.itemId ?? $0.id, $0) }, uniquingKeysWith: { first, _ in first })
        bySource = Dictionary(document.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        filesByID = Dictionary(document.files.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        libraryGroups = Dictionary(
            ((document.albums ?? []) + (document.artists ?? [])).map { ($0.ref, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        byFileRef = Dictionary(document.files.compactMap { song in song.fileRef.map { ($0, song) } }, uniquingKeysWith: { first, _ in first })
        savedByItem = Dictionary(document.saved.map { ($0.itemId, $0) }, uniquingKeysWith: { first, _ in first })
        var itemsByKey: [String: Set<String>] = [:]
        for saved in document.saved {
            for key in saved.keys { itemsByKey[key, default: []].insert(saved.itemId) }
        }
        for song in document.items + document.files where song.mediaKind != "podcast_episode" {
            for key in song.originKeys ?? [] {
                itemsByKey[key, default: []].insert(song.itemId ?? song.id)
            }
        }
        self.itemsByKey = itemsByKey
    }

    /// The same GUID membership used by the web show against the station library.
    public var stationPodcastEpisodeGUIDs: Set<String> {
        Set(document.files.compactMap { song in
            guard song.mediaKind == "podcast_episode",
                  let guid = song.podcastEpisodeGuid, !guid.isEmpty else { return nil }
            return guid
        })
    }

    public var cursor: String { document.cursor }
    public var playlists: [SyncPlaylist] { document.playlists }

    /// The library's album groups, in the catalog's order.
    public var albumGroups: [SyncLibraryGroup] { document.albums ?? [] }

    /// The library's artist groups, in the catalog's order.
    public var artistGroups: [SyncLibraryGroup] { document.artists ?? [] }

    public func playlist(ref: Ref) -> SyncPlaylist? {
        playlists.first { $0.ref == ref }
    }

    public func customPlaylistArtworkID(_ playlist: SyncPlaylist) -> String? {
        guard case let .object(covers)? = document.settings["playlist_covers"],
              case let .string(id)? = covers[playlist.name], !id.isEmpty else { return nil }
        return id
    }

    public func playlistArtwork(_ playlist: SyncPlaylist) -> MediaPath? {
        let song = PlaylistArtworkPolicy.choose(
            ids: projectedPlaylistIDs(playlist), preferred: customPlaylistArtworkID(playlist), resolve: { byItem[$0] },
            hasArtwork: { song in
                song.artwork != nil
                    || (song.ref != nil && (song.source != .preview || song.cover?.isEmpty == false))
            }
        )
        return song.flatMap { playable($0).artworkURL }
    }

    public func playlistItemIDs(_ playlist: SyncPlaylist) -> [String]? {
        let ids = projectedPlaylistIDs(playlist)
        // A legacy reference can survive even if its item is no longer available.
        return playlist.itemIds != nil || ids.count == playlist.items.count ? ids : nil
    }

    private func projectedPlaylistIDs(_ playlist: SyncPlaylist) -> [String] {
        playlist.itemIds ?? playlist.items.compactMap { byRef[$0].map { $0.itemId ?? $0.id } }
    }

    func remotePlaybackSong(ref: Ref, trackID: String?) -> CollectionSong? {
        if ref.hasPrefix("file:") { return byFileRef[ref] }
        if let trackID {
            // Keep the rendition captured by a queued row, even if the preferred file changes.
            return song(sourceID: trackID)
        }
        return byRef[ref]
    }

    public func song(sourceID: String) -> CollectionSong? {
        filesByID[sourceID] ?? bySource[sourceID]
    }

    public func albumGroup(for item: PlayableItem) -> SyncLibraryGroup? {
        guard let albums = document.albums else { return nil }
        if let trackID = item.trackID,
           let direct = albums.first(where: { $0.fileIds.contains(trackID) }) {
            return direct
        }
        if !item.album.isEmpty {
            let targetArtist = (item.albumArtist ?? item.artist).lowercased()
            return albums.first {
                $0.name.caseInsensitiveCompare(item.album) == .orderedSame
                    && (targetArtist.isEmpty || ($0.subtitle ?? "").lowercased() == targetArtist)
            }
        }
        return nil
    }

    public func artistGroup(for item: PlayableItem) -> SyncLibraryGroup? {
        guard let artists = document.artists else { return nil }
        if let trackID = item.trackID,
           let direct = artists.first(where: { $0.fileIds.contains(trackID) }) {
            return direct
        }
        let target = item.artist
        guard !target.isEmpty else { return nil }
        return artists.first { $0.name.caseInsensitiveCompare(target) == .orderedSame }
    }

    public func albumRef(for item: PlayableItem) -> Ref? {
        albumGroup(for: item)?.ref
    }

    public func artistRef(for item: PlayableItem) -> Ref? {
        artistGroup(for: item)?.ref
    }

    public func albumSiblings(for item: PlayableItem) -> (contextId: String?, readings: [LoudnessReading]) {
        guard let group = albumGroup(for: item) else { return (nil, []) }
        let readings = group.fileIds.compactMap { fileID -> LoudnessReading? in
            guard let song = filesByID[fileID] else { return nil }
            return LoudnessReading(
                loudnessLufs: song.loudnessLufs,
                loudnessPeakDbtp: song.loudnessPeakDbtp,
                durationSec: song.duration
            )
        }
        return (group.ref, readings)
    }

    /// Applies an immediate in-memory metadata update so rows and players reflect edits before the next sync.
    public func optimisticallyUpdatingMetadata(
        ref: Ref,
        trackID: String? = nil,
        title: String,
        artist: String,
        album: String,
        albumArtist: String?
    ) -> SyncCollection {
        var updated = document
        func rewrite(_ song: CollectionSong) -> CollectionSong {
            let matchesRef = song.fileRef == ref || song.ref == ref
            let matchesTrackID = trackID.map { song.id == $0 } ?? false
            guard matchesRef || matchesTrackID else { return song }
            var copy = song
            copy.title = title
            copy.artist = artist
            copy.album = album.isEmpty ? nil : album
            copy.albumArtist = albumArtist
            return copy
        }
        updated.items = updated.items.map(rewrite)
        updated.files = updated.files.map(rewrite)
        return SyncCollection(updated)
    }

    /// Metadata belongs to the rendition represented by the row.
    public func editableMusicFile(ref: Ref, trackID: String? = nil) -> CollectionSong? {
        let file: CollectionSong?
        if ref.hasPrefix("file:") {
            file = byFileRef[ref]
        } else if let trackID {
            file = filesByID[trackID].flatMap { $0.ref == ref ? $0 : nil }
        } else {
            file = byRef[ref].flatMap { filesByID[$0.id] }
        }
        guard let file, file.fileRef != nil, file.mediaKind == nil || file.mediaKind == "music" else { return nil }
        return file
    }

    public func fileArtwork(_ song: CollectionSong) -> MediaPath? {
        guard let fileRef = song.fileRef else { return nil }
        let path = "\(MediaAccess.prefix)\(fileRef)/artwork"
        guard let revision = song.artworkRevision else { return path }
        return "\(path)?revision=\(revision)"
    }

    fileprivate func trackShareCapsule(forFileID id: String) -> TrackShareCapsule? {
        filesByID[id]?.trackShareCapsule
    }

    fileprivate func trackShareCapsule(for item: PlayableItem) -> TrackShareCapsule? {
        guard let path = item.streamURL, path.hasPrefix(MediaAccess.prefix) else { return nil }
        let ref = String(path.dropFirst(MediaAccess.prefix.count))
        // Match the source named by playback. In particular, a file Ref must
        // never fall back to the collection item's preferred rendition.
        let song = ref.hasPrefix("file:") ? byFileRef[ref] : byRef[ref]
        return song?.trackShareCapsule
    }

    /// The stable command target, even when playback refers to an exact file.
    public func itemRef(for item: PlayableItem) -> Ref? {
        if let itemID = item.itemID, let ref = byItem[itemID]?.ref { return ref }
        guard let path = item.streamURL, path.hasPrefix(MediaAccess.prefix) else { return nil }
        let ref = String(path.dropFirst(MediaAccess.prefix.count))
        if ref.hasPrefix("catalog_track:") || ref.hasPrefix("item:") { return ref }
        return byFileRef[ref]?.ref
    }

    /// Resolves a playable item to its synced station song when present.
    public func stationSong(for item: PlayableItem, savedRef: Ref? = nil) -> CollectionSong? {
        if let savedRef {
            if let song = byRef[savedRef], song.unavailable != true {
                return song
            }
            if savedRef.hasPrefix("item:") {
                let itemID = String(savedRef.dropFirst("item:".count))
                if let song = byItem[itemID], song.unavailable != true {
                    return song
                }
            }
        }
        if let stationRef = item.stationFileRef, let file = byFileRef[stationRef], file.unavailable != true {
            return file
        }
        if let trackID = item.trackID, let song = song(sourceID: trackID), song.unavailable != true {
            return song
        }
        if let itemID = item.itemID, let song = byItem[itemID], song.unavailable != true {
            return song
        }
        if let ref = MediaAccess.ref(from: item.streamURL) {
            if let song = byFileRef[ref] ?? byRef[ref], song.unavailable != true {
                return song
            }
            if ref.hasPrefix("catalog_track:") {
                let matchingIDs = Set((item.collectionKeys ?? []).flatMap { itemsByKey[$0] ?? [] })
                if matchingIDs.count == 1, let matchingID = matchingIDs.first,
                   let song = byItem[matchingID], song.unavailable != true {
                    return song
                }
            }
        }
        if let song = bySource[item.id], song.unavailable != true {
            return song
        }
        return nil
    }

    /// An empty declaration on a Sync row leaves the client to project
    /// collection controls from the reference and the current snapshot.
    public func collectionActions(
        for ref: Ref, declared: [Action], canWrite: Bool, keys: [String] = [], favouriteCanSave: Bool = false
    ) -> [Action] {
        let otherActions = declared.filter { !collectionPolicyActions.contains($0) }
        guard canWrite else { return otherActions }

        let bookmarkKind = Self.bookmarkKind(ref)
        let isCatalogSong = ref.hasPrefix("catalog_track:")
        let directSong = byRef[ref]
        let matchingIDs = Set(isCatalogSong ? keys.flatMap { itemsByKey[$0] ?? [] } : [])
        let matchingID = matchingIDs.count == 1 ? matchingIDs.first : nil
        let song = directSong ?? matchingID.flatMap { byItem[$0] }
        let savedSong = (directSong.map { $0.itemId ?? $0.id } ?? matchingID).flatMap { savedByItem[$0] }
        let isMusic = song.map { $0.mediaKind != "podcast_episode" }
            ?? ((isCatalogSong && (!keys.isEmpty || !declared.isEmpty))
                || (ref.hasPrefix("item:") && !declared.isEmpty))
        let canManageSong = isMusic && matchingIDs.count <= 1
        let bookmarked = bookmarkKind.map { bookmarkMatches(ref, kind: $0, keys: keys) } ?? []
        let saved = bookmarkKind != nil ? !bookmarked.isEmpty : savedSong != nil
        let held = saved || song.map { $0.inLibrary != false } == true
        let isOnlineOnly = song.map { $0.source == .preview } ?? true
        let allowsSave = declared.isEmpty || declared.contains(.save) || declared.contains(.unsave)
        let allowsFavourite = declared.isEmpty || declared.contains(.favourite) || declared.contains(.unfavourite)
        let allowsPlaylist = declared.isEmpty || declared.contains(.addToPlaylist)
        return otherActions + collectionPolicy(
            canWrite: canWrite,
            canSave: allowsSave && ((canManageSong && isOnlineOnly) || (bookmarkKind != nil && bookmarked.count <= 1)),
            saved: saved,
            canFavourite: allowsFavourite && canManageSong,
            held: held || favouriteCanSave,
            favourited: savedSong?.favourite == true,
            canAddToPlaylist: allowsPlaylist && canManageSong
        )
    }

    public static func bookmarkKind(_ ref: Ref) -> Bookmark.Kind? {
        switch ref.split(separator: ":", maxSplits: 1).first {
        case "artist", "catalog_artist": .artist
        case "album", "catalog_album": .album
        default: nil
        }
    }

    private func bookmarkMatches(_ ref: Ref, kind: Bookmark.Kind, keys: [String]) -> [Bookmark] {
        let keys = Set(keys)
        return document.savedEntities.filter {
            $0.kind == kind && ($0.ref == ref || !keys.isDisjoint(with: $0.keys))
        }
    }

    public static func legacyPlaylistID(name: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return "playlist:" + (name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name)
    }

    public var playlistPinAliases: [(legacy: String, current: Ref)] {
        document.playlists.map { (Self.legacyPlaylistID(name: $0.name), $0.ref) }
    }

    public func items(for destination: String?, resume: RemotePlaybackState? = nil) -> PlayableItemsResponse {
        let items: [PlayableItem]
        var title: String?
        switch destination {
        case nil:
            items = [
                folder("recently-played", "Recently Played"), folder("favourites", "Favourites"),
                folder("playlists", "Playlists"), folder("podcasts", "Podcasts"),
                folder("radio", "Radio Seeds"), folder("all-tracks", "All Tracks"),
                folder("bookmarks", "Bookmarks"),
            ] + [
                document.albums.map { _ in folder("albums", "Albums") },
                document.artists.map { _ in folder("artists", "Artists") },
            ].compactMap { $0 }
        case "albums":
            items = (document.albums ?? []).map(libraryFolder)
        case "artists":
            items = (document.artists ?? []).map(libraryFolder)
        case "all-tracks":
            items = document.items.filter { $0.inLibrary != false }.map(playable)
        case "favourites":
            items = document.saved.filter(\.favourite).compactMap { byItem[$0.itemId].map(playable) }
        case "playlists":
            items = document.playlists.map {
                PlayableItem(id: $0.ref, kind: "collection", title: $0.name, subtitle: "",
                        artworkURL: playlistArtwork($0), isBrowsable: true)
            }
        case "bookmarks":
            items = document.savedEntities.compactMap { bookmark in
                guard let ref = bookmark.ref, Self.bookmarkKind(ref) == bookmark.kind else { return nil }
                return folder(ref, bookmark.name, subtitle: bookmark.artist)
            }
        case "podcasts":
            items = document.shows.compactMap { show in
                show.ref.map { folder($0, show.title, subtitle: show.author ?? "") }
            }
        case "station-podcasts":
            items = document.shows.map { folder("podcast:\($0.id)", $0.title, subtitle: $0.author ?? "") }
        case "radio":
            items = document.items.filter { $0.mediaKind != "podcast_episode" && $0.source != .preview }.map(playable)
        case "recently-played":
            let source = resume?.trackID
            let file = document.files.first { $0.id == source }
            var item: CollectionSong?
            if case let .string(id)? = resume?.track?["item_id"] { item = byItem[id] }
            let song = file ?? item ?? source.flatMap { byItem[$0] ?? byRef[$0] ?? bySource[$0] }
            items = song.map { [playable($0, exactFile: file != nil)] } ?? previewResume(resume)
        case let id? where id.hasPrefix("playlist:"):
            let name = String(id.dropFirst("playlist:".count))
            let playlist = playlist(ref: id)
                ?? document.playlists.first { Self.legacyPlaylistID(name: $0.name) == id || $0.name == name }
            title = playlist?.name
            items = playlist.map { list in
                if let ids = list.itemIds { return ids.compactMap { byItem[$0].map(playable) } }
                return list.items.compactMap { byRef[$0].map(playable) }
            } ?? []
        case let id? where id.hasPrefix("podcast:"):
            let feed = String(id.dropFirst("podcast:".count))
            title = document.shows.first { $0.id == feed }?.title
            items = document.files.filter { $0.mediaKind == "podcast_episode" && $0.podcastFeedId == feed }
                .map { playable($0, exactFile: true) }
        default:
            let group = destination.flatMap { libraryGroups[$0] }
            title = group?.name
            items = group?.fileIds.compactMap { filesByID[$0] }.map { playable($0, exactFile: true) } ?? []
        }
        return PlayableItemsResponse(id: destination, title: title, items: items, status: "ok", playbackState: resume, total: items.count)
    }

    public var hasAlbumBrowseMetadata: Bool { document.albumGenres != nil }

    public var albumGenres: [String] { document.albumGenres ?? [] }

    public var albumYears: [Int] {
        Set((document.albums ?? []).compactMap { $0.albumBrowse?.year }).sorted(by: >)
    }

    public func libraryAlbums(
        sort: AlbumBrowsePolicy.Sort, filter: AlbumBrowsePolicy.Filter, locale: Locale
    ) -> [PlayableItem] {
        AlbumBrowsePolicy.project(
            document.albums ?? [],
            sort: hasAlbumBrowseMetadata ? sort : Self.legacyAlbumSort(sort),
            filter: hasAlbumBrowseMetadata ? filter : .none,
            title: \.name, artist: { $0.subtitle ?? "" }, browse: \.albumBrowse, locale: locale
        ).map(libraryFolder)
    }

    public static func cachedLibraryAlbums(
        _ items: [PlayableItem], sort: AlbumBrowsePolicy.Sort, locale: Locale
    ) -> [PlayableItem] {
        AlbumBrowsePolicy.project(
            items, sort: legacyAlbumSort(sort), filter: .none,
            title: \.title, artist: \.subtitle, browse: { _ in nil }, locale: locale
        )
    }

    public static func legacyAlbumSort(_ sort: AlbumBrowsePolicy.Sort) -> AlbumBrowsePolicy.Sort {
        AlbumBrowsePolicy.legacySorts.contains(sort) ? sort : AlbumBrowsePolicy.defaultSort
    }

    /// Songs shares Sync's newest-first item order with the web Library.
    /// The generic collection projection remains available to other surfaces.
    public func librarySongs(
        sort: LibrarySongsPolicy.Sort, filter: String, locale: Locale
    ) -> [PlayableItem] {
        let songs = document.items.filter { song in
            song.inLibrary != false && song.mediaKind != "podcast_episode"
                && (song.podcastEpisodeGuid ?? "").isEmpty
                && LibrarySongsPolicy.showsSong(filter: filter, stationFile: song.source != .preview)
        }
        return LibrarySongsPolicy.order(
            songs, sort: sort, title: \.title,
            favourite: { savedByItem[$0.itemId ?? $0.id]?.favourite == true },
            compareTitles: { $0.compare($1, locale: locale) }
        ).map(playable)
    }

    /// Older browse caches have their original newest-first order and media
    /// paths. Use those paths and cached account favourites when present.
    public static func cachedLibrarySongs(
        _ items: [PlayableItem], favourites: [PlayableItem], sort: LibrarySongsPolicy.Sort, filter: String, locale: Locale
    ) -> [PlayableItem] {
        let favouriteIDs = Set(favourites.map { $0.itemID ?? $0.id })
        let songs = items.filter { item in
            let path = item.streamURL ?? ""
            let stationFile = path.hasPrefix("/api/static/stream/") || path.hasPrefix(MediaAccess.prefix + "file:")
            return item.kind != "podcast_episode"
                && LibrarySongsPolicy.showsSong(filter: filter, stationFile: stationFile)
        }
        return LibrarySongsPolicy.order(
            songs, sort: sort, title: \.title, favourite: { favouriteIDs.contains($0.itemID ?? $0.id) },
            compareTitles: { $0.compare($1, locale: locale) }
        )
    }

    private func folder(_ id: String, _ title: String, subtitle: String = "") -> PlayableItem {
        PlayableItem(id: id, kind: "collection", title: title, subtitle: subtitle, isBrowsable: true)
    }

    private func libraryFolder(_ group: SyncLibraryGroup) -> PlayableItem {
        let artwork = group.fileIds.first.flatMap { filesByID[$0]?.fileRef }
        return PlayableItem(id: group.ref, kind: "collection", title: group.name, subtitle: group.subtitle ?? "",
                       artworkURL: artwork.map { MediaAccess.prefix + $0 + "/artwork" }, isBrowsable: true)
    }

    private func previewResume(_ state: RemotePlaybackState?) -> [PlayableItem] {
        guard let state, let track = state.track,
              case let .string(ref)? = track["media_ref"], ref.hasPrefix("catalog_track:"),
              case let .string(title)? = track["title"] else { return [] }
        var artist = ""
        if case let .string(name)? = track["artist"] { artist = name }
        return [PlayableItem(id: ref, kind: "playable", trackID: state.trackID, title: title, subtitle: artist, artist: artist,
                        artworkURL: MediaAccess.prefix + ref + "/artwork", streamURL: MediaAccess.prefix + ref,
                        isPlayable: true)]
    }

    public func playable(_ song: CollectionSong) -> PlayableItem { playable(song, exactFile: false) }

    private func playable(_ song: CollectionSong, exactFile: Bool) -> PlayableItem {
        let itemID = song.itemId ?? song.id
        let ref = (exactFile ? song.fileRef : nil) ?? song.ref
        let revisedArtwork = filesByID[song.id].flatMap { file in
            file.artworkRevision == nil ? nil : fileArtwork(file)
        }
        let podcastKeys = song.mediaKind == "podcast_episode" ? PodcastProgressStore.episodeKeys(
            enclosure: nil, feed: song.podcastRssUrl, subscription: song.podcastFeedId, guid: song.podcastEpisodeGuid
        ) : nil
        return PlayableItem(
            id: itemID, kind: song.mediaKind ?? "track", trackID: song.id, itemID: itemID,
            title: song.title, subtitle: [song.artist, song.album ?? ""].filter { !$0.isEmpty }.joined(separator: " - "),
            artist: song.artist, album: song.album ?? "", albumArtist: song.albumArtist,
            durationSec: song.duration.flatMap { Int(exactly: $0.rounded(.towardZero)) },
            artworkURL: song.artwork ?? revisedArtwork
                ?? ref.map { "\(MediaAccess.prefix)\($0)/artwork" },
            streamURL: ref.map { MediaAccess.prefix + $0 },
            loudnessLufs: song.loudnessLufs,
            loudnessPeakDbtp: song.loudnessPeakDbtp,
            podcastProgressKeys: podcastKeys,
            listeningEvidence: ListeningEvidence(
                youtubeID: song.source == .preview ? song.id : song.youtubeId,
                podcastFeedID: song.podcastFeedId ?? song.podcastRssUrl,
                podcastEpisodeID: song.podcastEpisodeGuid
            ),
            trackShareCapsule: song.trackShareCapsule,
            isPlayable: song.unavailable != true
        )
    }
}

private extension CollectionSong {
    var trackShareCapsule: TrackShareCapsule? {
        TrackSharePolicy.capsule(
            video: source == .preview ? id : youtubeId, unavailable: unavailable == true,
            podcast: mediaKind == "podcast_episode" || podcastEpisodeGuid?.isEmpty == false,
            rawTitle: title, rawArtist: artist, rawAlbum: album, duration: duration
        )
    }
}

extension PlayableItem {
    public func trackShareURL(in collection: SyncCollection?, heldTrackID: String? = nil) -> URL? {
        guard isPlayable, kind != "podcast_episode", podcastProgressKeys == nil else { return nil }
        if let heldTrackID, heldTrackID != trackID {
            return collection?.trackShareCapsule(forFileID: heldTrackID)?.url
        }
        return (trackShareCapsule ?? collection?.trackShareCapsule(for: self))?.url
    }

    public var stationFileRef: Ref? {
        let prefix = MediaAccess.prefix + "file:"
        guard let streamURL, streamURL.hasPrefix(prefix) else { return nil }
        return String(streamURL.dropFirst(MediaAccess.prefix.count))
    }
}
