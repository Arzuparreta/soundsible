import Foundation
import SoundsibleContract
import XCTest
@testable import SoundsibleCore

final class SyncCollectionTests: XCTestCase {
    private func data() throws -> Data {
        let root = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        return try Data(contentsOf: root.appendingPathComponent("shared/contracts/api/examples/sync.json"))
    }

    func testEditTargetsTheExactRenditionAndVersionsArtwork() throws {
        var document = try JSONDecoder().decode(SyncDocument.self, from: data())
        let primary = CollectionSong(ref: "item:song", fileRef: "file:primary", id: "primary", title: "Primary", artist: "")
        let alternate = CollectionSong(
            ref: "item:song", fileRef: "file:alternate", id: "alternate", title: "Alternate", artist: "",
            artworkRevision: "new-2"
        )
        let episode = CollectionSong(
            ref: "item:episode", fileRef: "file:episode", id: "episode", title: "Episode", artist: "", mediaKind: "podcast_episode"
        )
        document.items = [primary, episode]
        document.files = [primary, alternate, episode]
        let collection = SyncCollection(document)

        XCTAssertEqual(collection.editableMusicFile(ref: "item:song"), primary)
        XCTAssertEqual(collection.editableMusicFile(ref: "item:song", trackID: "alternate"), alternate)
        XCTAssertEqual(collection.editableMusicFile(ref: "file:alternate"), alternate)
        XCTAssertNil(collection.editableMusicFile(ref: "item:song", trackID: "episode"))
        XCTAssertNil(collection.editableMusicFile(ref: "file:episode"))
        XCTAssertNil(collection.editableMusicFile(ref: "catalog_track:song"))
        let artwork = try XCTUnwrap(collection.fileArtwork(alternate))
        let baseURL = try XCTUnwrap(URL(string: "https://station.example"))
        XCTAssertEqual(artwork, "/api/v1/media/file:alternate/artwork?revision=new-2")
        XCTAssertEqual(MediaAccess.stationArtworkURL(for: artwork, baseURL: baseURL)?.query, "revision=new-2")
        XCTAssertNil(MediaAccess.stationArtworkURL(for: artwork + "&key=other", baseURL: baseURL))
        XCTAssertNil(MediaAccess.stationURL(for: artwork, baseURL: baseURL))
    }

    func testPlaylistFromSyncKeepsItemIdentityAndMediaReference() throws {
        let document = try JSONDecoder().decode(SyncDocument.self, from: data())
        let projected = SyncCollection(document)
        let playlist = try XCTUnwrap(projected.items(for: "playlists").items.first)
        let rows = projected.items(for: playlist.id).items

        XCTAssertEqual(playlist.id, document.playlists.first?.ref)
        XCTAssertEqual(rows.map(\.streamURL), document.playlists.first?.items.map { MediaAccess.prefix + $0 })
        XCTAssertEqual(projected.items(for: "playlist:\(playlist.title)").items, rows)
        XCTAssertEqual(SyncCollection.legacyPlaylistID(name: "Road Mix / É"), "playlist:Road%20Mix%20%2F%20%C3%89")
    }

    func testPlaylistArtworkUsesCustomMemberOrFirstAvailableArtwork() throws {
        var document = try JSONDecoder().decode(SyncDocument.self, from: data())
        let playlist = SyncPlaylist(ref: "playlist:road", name: "Road", items: ["item:saved", "item:a", "item:b"])
        document.playlists = [playlist]
        document.items = [
            CollectionSong(ref: "item:saved", id: "saved", title: "No picture", artist: "", source: .preview),
            CollectionSong(ref: "item:a", id: "a", title: "A", artist: ""),
            CollectionSong(ref: "item:b", id: "b", title: "B", artist: ""),
        ]
        XCTAssertEqual(SyncCollection(document).playlistArtwork(playlist), "/api/v1/media/item:a/artwork")

        document.items[0].artwork = "/api/v1/media/image/preview"
        XCTAssertEqual(SyncCollection(document).playlistArtwork(playlist), "/api/v1/media/image/preview")

        document.settings["playlist_covers"] = .object(["Road": .string("b")])
        let collection = SyncCollection(document)
        XCTAssertEqual(collection.playlistArtwork(playlist), "/api/v1/media/item:b/artwork")
        XCTAssertEqual(collection.items(for: "playlists").items.first?.artworkURL, collection.playlistArtwork(playlist))

        document.settings["playlist_covers"] = .object(["Road": .string("removed")])
        XCTAssertEqual(SyncCollection(document).playlistArtwork(playlist), "/api/v1/media/image/preview")
    }

    func testLibrarySongsKeepsSyncOrderForTiesAndUsesAccountMarksAndStationFiles() throws {
        var document = try JSONDecoder().decode(SyncDocument.self, from: data())
        document.items = [
            CollectionSong(id: "file-new", itemId: "new", title: "Zebra", artist: "Band"),
            CollectionSong(id: "video", itemId: "saved", title: "Áloe", artist: "Band", source: .preview),
            CollectionSong(id: "file-old", itemId: "old", title: "Áloe", artist: "Band"),
            CollectionSong(id: "episode", title: "Episode", artist: "", mediaKind: "podcast_episode"),
            CollectionSong(id: "list-only", title: "Aardvark", artist: "", source: .preview, inLibrary: false),
        ]
        document.saved = [
            SavedSong(itemId: "saved", keys: [], favourite: true),
            SavedSong(itemId: "old", keys: [], favourite: true),
            SavedSong(itemId: "new", keys: [], favourite: false),
        ]
        let restored = try JSONDecoder().decode(SyncDocument.self, from: JSONEncoder().encode(document))
        let collection = SyncCollection(restored)
        let locale = Locale(identifier: "es")
        XCTAssertEqual(collection.librarySongs(sort: .recent, filter: "all", locale: locale).map(\.id),
                       ["new", "saved", "old"])
        XCTAssertEqual(collection.librarySongs(sort: .az, filter: "all", locale: locale).map(\.id),
                       ["saved", "old", "new"])
        XCTAssertEqual(collection.librarySongs(sort: .fav, filter: "all", locale: locale).map(\.id),
                       ["saved", "old", "new"])
        let files = collection.librarySongs(sort: .fav, filter: "downloaded", locale: locale)
        XCTAssertEqual(files.map(\.id), ["old", "new"])
        let rows = BrowseCollectionFilter.rows(files, filter: .tracks, text: "band")
        XCTAssertEqual(rows.map { $0.item.id }, ["old", "new"])
        XCTAssertEqual(rows.map(\.playbackIndex), [0, 1])
        let search = BrowseCollectionFilter.rows(files, filter: .tracks, text: "zebra")
        XCTAssertEqual(search.map { $0.item.id }, ["new"])
        XCTAssertEqual(search.map(\.playbackIndex), [0])
    }

    func testCachedLibrarySongsUsesLegacyMediaPathsAndFavourites() throws {
        let data = Data("""
        [
          {"id":"video", "title":"Zebra", "stream_url":"/api/preview/stream/video"},
          {"id":"file", "title":"Áloe", "stream_url":"/api/static/stream/file"}
        ]
        """.utf8)
        let items = try JSONDecoder().decode([PlayableItem].self, from: data)
        let locale = Locale(identifier: "es")
        let all = SyncCollection.cachedLibrarySongs(items, favourites: [items[1]], sort: .fav, filter: "all", locale: locale)
        XCTAssertEqual(all.map(\.id), ["file", "video"])
        let downloaded = SyncCollection.cachedLibrarySongs(items, favourites: [items[0]], sort: .fav,
                                                           filter: "downloaded", locale: locale)
        XCTAssertEqual(downloaded.map(\.id), ["file"])
    }

    func testLibraryAlbumsUsesStationRanksAndFiltersFromSavedSnapshot() throws {
        var document = try JSONDecoder().decode(SyncDocument.self, from: data())
        document.albumGenres = ["Jazz", "Rock"]
        document.albums = [
            SyncLibraryGroup(ref: "album:z", name: "Zoo", subtitle: "Alpha",
                             albumBrowse: SyncAlbumBrowse(genre: "ROCK", year: 1994, newest: 2, byGenre: 1, byYear: 3, frequent: 1),
                             fileIds: []),
            SyncLibraryGroup(ref: "album:a", name: "Ámbar", subtitle: "Zulu",
                             albumBrowse: SyncAlbumBrowse(genre: "Rock", year: 1994, newest: 1, byGenre: 3, byYear: 2),
                             fileIds: []),
            SyncLibraryGroup(ref: "album:b", name: "Beta", subtitle: "Beta",
                             albumBrowse: SyncAlbumBrowse(genre: "Jazz", newest: 3, byGenre: 2, byYear: 1),
                             fileIds: []),
        ]
        let restored = try JSONDecoder().decode(SyncDocument.self, from: JSONEncoder().encode(document))
        let collection = SyncCollection(restored)
        let locale = Locale(identifier: "es")
        func titles(_ sort: AlbumBrowsePolicy.Sort, _ filter: AlbumBrowsePolicy.Filter = .none) -> [String] {
            collection.libraryAlbums(sort: sort, filter: filter, locale: locale).map(\.title)
        }

        XCTAssertEqual(titles(.alphabeticalByName), ["Ámbar", "Beta", "Zoo"])
        XCTAssertEqual(titles(.alphabeticalByArtist), ["Zoo", "Beta", "Ámbar"])
        XCTAssertEqual(titles(.newest), ["Ámbar", "Zoo", "Beta"])
        XCTAssertEqual(titles(.byYear), ["Ámbar", "Zoo"])
        XCTAssertEqual(titles(.frequent), ["Zoo"])
        XCTAssertEqual(titles(.frequent, .genre("rock")), ["Zoo", "Ámbar"])
        XCTAssertEqual(titles(.newest, .year(1994)), ["Ámbar", "Zoo"])
        XCTAssertEqual(titles(.alphabeticalByName, .genre("rock")), ["Ámbar", "Zoo"])
        XCTAssertEqual(titles(.newest, .year(2001)), [])
        XCTAssertEqual(collection.albumGenres, ["Jazz", "Rock"])
        XCTAssertEqual(collection.albumYears, [1994])
        XCTAssertEqual(AlbumBrowsePolicy.Filter(stored: AlbumBrowsePolicy.Filter.genre("Rock").stored), .genre("Rock"))
    }

    func testLibraryAlbumsKeepsLegacySnapshotsBrowsable() throws {
        var document = try JSONDecoder().decode(SyncDocument.self, from: data())
        document.albums = [
            SyncLibraryGroup(ref: "album:z", name: "Zoo", subtitle: "Alpha", fileIds: []),
            SyncLibraryGroup(ref: "album:a", name: "Ámbar", subtitle: "Zulu", fileIds: []),
        ]
        let collection = SyncCollection(document)
        let locale = Locale(identifier: "es")
        XCTAssertFalse(collection.hasAlbumBrowseMetadata)
        XCTAssertEqual(collection.libraryAlbums(sort: .frequent, filter: .year(1994), locale: locale).map(\.title),
                       ["Ámbar", "Zoo"])
        XCTAssertEqual(SyncCollection.cachedLibraryAlbums(collection.items(for: "albums").items,
                                                          sort: .alphabeticalByArtist, locale: locale).map(\.title),
                       ["Zoo", "Ámbar"])
    }

    func testLibraryGroupsUseOrderedFilesAndKeepBookmarkScopeIndependent() throws {
        var document = try JSONDecoder().decode(SyncDocument.self, from: data())
        let oldCollection = SyncCollection(document)
        XCTAssertFalse(oldCollection.items(for: nil).items.contains { ["albums", "artists"].contains($0.id) })

        let opening = CollectionSong(ref: "item:one", fileRef: "file:opening", id: "opening",
                                     itemId: "one", title: "Opening", artist: "Lead", album: "Record")
        let alternate = CollectionSong(ref: "item:one", fileRef: "file:alternate", id: "alternate",
                                       itemId: "one", title: "Alternate", artist: "Lead", album: "Record")
        let ending = CollectionSong(ref: "item:two", fileRef: "file:ending", id: "ending",
                                    itemId: "two", title: "Ending", artist: "Guest", album: "Record")
        document.files = [ending, alternate, opening]
        document.items = [alternate, ending]
        document.albums = [SyncLibraryGroup(ref: "album:local", name: "Record", subtitle: "Lead",
                                            fileIds: ["opening", "ending"])]
        document.artists = [SyncLibraryGroup(ref: "artist:guest", name: "Guest", fileIds: ["ending"])]
        let restored = try JSONDecoder().decode(SyncDocument.self, from: JSONEncoder().encode(document))
        let collection = SyncCollection(restored)
        let albums = collection.items(for: "albums").items
        XCTAssertEqual(albums.map(\.id), ["album:local"])
        XCTAssertEqual(albums.map(\.subtitle), ["Lead"])
        XCTAssertEqual(collection.items(for: "bookmarks"), oldCollection.items(for: "bookmarks"))
        XCTAssertEqual(collection.items(for: "artists").items.map(\.id), ["artist:guest"])

        let detail = collection.items(for: "album:local")
        let rows = detail.items
        XCTAssertEqual(detail.title, "Record")
        XCTAssertEqual(rows.map(\.trackID), ["opening", "ending"])
        XCTAssertEqual(rows.map(\.streamURL), ["file:opening", "file:ending"].map { MediaAccess.prefix + $0 })
        XCTAssertEqual(collection.itemRef(for: rows[0]), "item:one")
        XCTAssertEqual(collection.items(for: "artist:guest").items, [rows[1]])

        let filter = BrowseCollectionFilter(destination: "album:local")
        let filtered = BrowseCollectionFilter.rows(rows, filter: filter, text: "guest")
        XCTAssertEqual(filtered.map(\.item), [rows[1]])
        XCTAssertEqual(filtered.map(\.playbackIndex), [0])
        let queue = PlayQueue(items: rows)
        XCTAssertEqual(queue.current?.trackID, "opening")
        XCTAssertEqual(queue.upNext?.trackID, "ending")
        XCTAssertEqual(BrowseCollectionFilter.rows(albums, filter: .albums, text: "Record Lead").count, 1)

        var offline = OfflineLibrary(tracks: [
            OfflineTrack(trackID: "alternate", itemID: "one", filename: "alternate.m4a",
                         byteSize: 1, downloadedAt: .distantPast),
            OfflineTrack(trackID: "ending", itemID: "two", filename: "ending.m4a",
                         byteSize: 1, downloadedAt: .distantPast),
        ])
        XCTAssertNil(offline.heldTrackID(for: rows[0]))
        XCTAssertEqual(offline.heldTrackID(for: rows[1]), "ending")
        XCTAssertEqual(offline.pin(collectionID: "album:local", items: rows), [rows[0]])
        XCTAssertEqual(offline.tracks["ending"]?.pinnedBy, ["album:local"])
    }

    func testFollowedShowUsesItsPageReferenceAndKeepsStationDownloadsSeparate() throws {
        var document = try JSONDecoder().decode(SyncDocument.self, from: data())
        document.shows = [
            FollowedShow(ref: "show:example", id: "subscription", title: "Show", rssUrl: "https://example.test/rss")
        ]
        let collection = SyncCollection(document)

        XCTAssertEqual(collection.items(for: "podcasts").items.map(\.id), ["show:example"])
        XCTAssertEqual(collection.items(for: "station-podcasts").items.map(\.id), ["podcast:subscription"])
    }

    func testSongActionsUseItemIdentityAndUnambiguousWireKeys() throws {
        var document = try JSONDecoder().decode(SyncDocument.self, from: data())
        let collection = SyncCollection(document)
        let ref = try XCTUnwrap(document.items.first?.ref)
        let row = try XCTUnwrap(collection.items(for: "favourites").items.first)
        let catalog: Ref = "catalog_track:opaque"
        let declared: [Action] = [.play, .save, .favourite, .addToPlaylist]
        let keys = ["yt:dQw4w9WgXcQ", "isrc:GBAAN9700011"]

        XCTAssertEqual(collection.itemRef(for: row), ref)
        XCTAssertEqual(collection.collectionActions(for: ref, declared: [], canWrite: true),
                       [.unsave, .unfavourite, .addToPlaylist])
        XCTAssertEqual(collection.collectionActions(for: catalog, declared: declared, canWrite: true, keys: keys),
                       [.play, .unsave, .unfavourite, .addToPlaylist])
        XCTAssertEqual(collection.collectionActions(for: catalog, declared: declared, canWrite: false, keys: keys),
                       [.play])
        XCTAssertEqual(collection.collectionActions(for: catalog, declared: [.save], canWrite: true, keys: keys),
                       [.unsave])
        XCTAssertEqual(collection.collectionActions(for: catalog, declared: declared, canWrite: true),
                       [.play, .save, .addToPlaylist])
        XCTAssertEqual(collection.collectionActions(for: catalog, declared: declared, canWrite: true, favouriteCanSave: true),
                       [.play, .save, .favourite, .addToPlaylist])

        document.items.append(CollectionSong(ref: "item:different", id: "different", title: "Different",
                                             artist: "", source: .preview, originKeys: ["isrc:GBAAN9700011"], inLibrary: false))
        document.playlists = []
        let ambiguous = SyncCollection(document)
        XCTAssertEqual(ambiguous.collectionActions(for: catalog, declared: declared, canWrite: true, keys: keys), [.play])
        XCTAssertEqual(ambiguous.collectionActions(for: "item:different", declared: [], canWrite: true),
                       [.save, .addToPlaylist])
    }

    func testFilesAndPodcastEpisodesProjectDistinctActions() throws {
        var document = try JSONDecoder().decode(SyncDocument.self, from: data())
        let file = try XCTUnwrap(document.items.last?.ref)
        let episode = CollectionSong(ref: "item:episode", fileRef: "file:episode", id: "episode",
                                     title: "Episode", artist: "Show", mediaKind: "podcast_episode",
                                     podcastFeedId: "subscription")
        document.items.append(episode)
        document.files.append(episode)
        let collection = SyncCollection(document)
        let row = try XCTUnwrap(collection.items(for: "podcast:subscription").items.first)

        XCTAssertEqual(row.streamURL, MediaAccess.prefix + "file:episode")
        XCTAssertEqual(collection.itemRef(for: row), episode.ref)
        XCTAssertEqual(collection.collectionActions(for: "item:episode", declared: [], canWrite: true), [])
        XCTAssertEqual(collection.collectionActions(for: file, declared: [], canWrite: true),
                       [.favourite, .addToPlaylist])
    }

    func testPodcastShowSearchFiltersLoadedTitlesAgainstStationFiles() throws {
        var document = try JSONDecoder().decode(SyncDocument.self, from: data())
        document.files += [
            CollectionSong(id: "local", title: "Renamed", artist: "Show",
                           mediaKind: "podcast_episode", podcastEpisodeGuid: "owned"),
            CollectionSong(id: "old", title: "Old download", artist: "Show", mediaKind: "podcast_episode"),
            CollectionSong(id: "music", title: "Music", artist: "Show", podcastEpisodeGuid: "remote")
        ]
        document.items.append(CollectionSong(id: "other", title: "Other", artist: "Show",
                                            mediaKind: "podcast_episode", podcastEpisodeGuid: "remote"))
        let stationGUIDs = SyncCollection(document).stationPodcastEpisodeGUIDs
        XCTAssertEqual(stationGUIDs, ["owned"])

        let local = Card(ref: "episode:local", title: "Café Stories", actions: [.play],
                         episode: EpisodeDetails(guid: "owned"))
        let remote = Card(ref: "episode:remote", title: "Cafe News", actions: [.play],
                          episode: EpisodeDetails(guid: "remote"))
        let old = Card(ref: "episode:old", title: "Older Page Card", subtitle: "Cafe", actions: [.play])
        let first = Page(kind: .show, ref: "show:feed", sections: [
            PageSection(id: "episodes", layout: .rows, cards: [remote, old])
        ], cursor: "2", partial: false, generatedAt: 1)
        let next = Page(kind: .show, ref: "show:feed", sections: [
            PageSection(id: "episodes", layout: .rows, cards: [remote, local])
        ], cursor: "4", partial: false, generatedAt: 2)
        let loaded = first.appending(next)
        let filtered = PodcastShowFilter(page: loaded, query: " CAFÉ ", downloadedOnly: true,
                                         stationEpisodeGUIDs: stationGUIDs)
        XCTAssertEqual(filtered.page.sections[0].cards, [local])
        XCTAssertEqual(filtered.page.cursor, "4")
        XCTAssertNil(filtered.emptyState)

        let titleOnly = PodcastShowFilter(page: loaded, query: "café", downloadedOnly: false,
                                          stationEpisodeGUIDs: stationGUIDs)
        XCTAssertEqual(titleOnly.page.sections[0].cards, [remote, local])
        XCTAssertEqual(PodcastShowFilter(page: loaded, query: "news", downloadedOnly: true,
                                         stationEpisodeGUIDs: stationGUIDs).emptyState, .noMatches)
        XCTAssertEqual(PodcastShowFilter(page: first, query: "", downloadedOnly: true,
                                         stationEpisodeGUIDs: stationGUIDs).emptyState, .noDownloads)
    }

    func testBookmarksMatchOnlyByRefOrUniqueSharedEvidence() throws {
        var document = try JSONDecoder().decode(SyncDocument.self, from: data())
        document.savedEntities.append(Bookmark(ref: "album:local", id: "b2", kind: .album, name: "Record",
                                               artist: "Björk", cover: "", destination: "/album/Record",
                                               keys: ["album:library:local"], addedAt: ""))
        let collection = SyncCollection(document)
        let exact = try XCTUnwrap(document.savedEntities.first?.ref)
        let rows = collection.items(for: "bookmarks").items
        XCTAssertEqual(rows.map(\.id), [exact, "album:local"])
        XCTAssertEqual(rows.map(\.subtitle), ["", "Björk"])
        XCTAssertEqual(collection.collectionActions(for: exact, declared: [.save, .open], canWrite: true),
                       [.open, .unsave])
        XCTAssertEqual(collection.collectionActions(for: "album:local", declared: [], canWrite: true), [.unsave])
        let renamed: Ref = "catalog_artist:other-ref"
        let actions: [Action] = [.open, .save]
        let keys = ["artist:deezer:42"]
        XCTAssertEqual(collection.collectionActions(for: renamed, declared: actions, canWrite: true, keys: keys),
                       [.open, .unsave])
        XCTAssertEqual(collection.collectionActions(for: renamed, declared: actions, canWrite: true), [.open, .save])

        document.savedEntities.append(Bookmark(ref: renamed, id: "b3", kind: .artist, name: "Other",
                                               artist: "", cover: "", destination: "/artist/Other",
                                               keys: ["artist:deezer:43"], addedAt: ""))
        XCTAssertEqual(SyncCollection(document).collectionActions(for: renamed, declared: actions,
                                                                   canWrite: true, keys: keys), [.open])
    }

    func testLegacyCacheKeepsOfflineCollectionAndRefreshesWithSameStationCursor() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = try JSONDecoder().decode(SyncDocument.self, from: data())
        struct LegacyCache: Encodable {
            let owner: String
            let document: SyncDocument
        }
        try JSONEncoder().encode(LegacyCache(owner: "pairing", document: legacy))
            .write(to: directory.appendingPathComponent("collection.json"))

        var current = legacy
        current.albumGenres = ["Jazz"]
        let transport = StubTransport([
            .init(status: 200, body: try JSONEncoder().encode(current)),
            .init(status: 304, body: Data()),
        ])
        let station = ServerConnection(baseURL: URL(string: "https://station.example")!, token: "session")
        let client = SoundsibleClient(transport: transport, tokenStore: InMemoryTokenStore(connection: station))
        let cache = CollectionCache(directory: directory, client: client)

        let offline = await cache.cached(owner: "pairing")
        XCTAssertEqual(offline?.items(for: "all-tracks").items, SyncCollection(legacy).items(for: "all-tracks").items)
        let refreshed = try await cache.refresh(using: station, owner: "pairing")
        XCTAssertEqual(refreshed.albumGenres, ["Jazz"])
        XCTAssertNil(transport.requests.first?.url?.query())

        let reopened = CollectionCache(directory: directory, client: client)
        let unchanged = try await reopened.refresh(using: station, owner: "pairing")
        XCTAssertEqual(unchanged.albumGenres, ["Jazz"])
        XCTAssertEqual(transport.requests.last?.url?.query(), "cursor=\(legacy.cursor)")
    }

    func testCacheKeepsItsSnapshotWhenTheStationReturns304OrFails() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try data()
        let document = try JSONDecoder().decode(SyncDocument.self, from: fixture)
        let transport = StubTransport([
            .init(status: 200, body: fixture), .init(status: 304, body: Data()), .init(status: 503, body: Data()),
        ])
        let station = ServerConnection(baseURL: URL(string: "https://station.example")!, token: "session")
        let store = InMemoryTokenStore(connection: station)
        let client = SoundsibleClient(transport: transport, tokenStore: store)
        let cache = CollectionCache(directory: directory, client: client)

        let first = try await cache.refresh(using: station, owner: "first-pairing").items(for: "all-tracks")
        let second = try await cache.refresh(using: station, owner: "first-pairing").items(for: "all-tracks")
        do {
            _ = try await cache.refresh(using: station, owner: "first-pairing")
            XCTFail("Expected refresh to fail")
        } catch {
            let retained = await cache.cached(owner: "first-pairing")?.items(for: "all-tracks")
            XCTAssertEqual(retained?.items, first.items)
        }
        let reopened = CollectionCache(directory: directory, client: client)
        let freshProcess = await reopened.cached(owner: "first-pairing")?.items(for: "all-tracks")
        let otherPairing = await reopened.cached(owner: "other-pairing")

        XCTAssertEqual(second.items, first.items)
        XCTAssertEqual(freshProcess?.items, first.items)
        XCTAssertNil(otherPairing)
        XCTAssertEqual(transport.requests.last?.url?.query(), "cursor=\(document.cursor)")
    }

    func testStationSongResolvesNewlySavedRefWithoutKeys() throws {
        let collection = SyncCollection(try JSONDecoder().decode(SyncDocument.self, from: data()))
        let catalogItem = PlayableItem(
            id: "catalog_track:deezer:999",
            kind: "playable",
            title: "Joga",
            streamURL: MediaAccess.prefix + "catalog_track:deezer:999",
            isPlayable: true
        )
        XCTAssertNil(collection.stationSong(for: catalogItem))
        let matched = collection.stationSong(for: catalogItem, savedRef: "item:5d41402a-bc4b-2a76-b971-9d911017c592")
        XCTAssertEqual(matched?.id, "dQw4w9WgXcQ")
    }
}
