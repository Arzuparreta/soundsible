import Foundation
import SoundsibleContract
import XCTest
@testable import SoundsibleCore

final class SyncCollectionTests: XCTestCase {
    private func data() throws -> Data {
        let root = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        return try Data(contentsOf: root.appendingPathComponent("shared/contracts/api/examples/sync.json"))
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
}
