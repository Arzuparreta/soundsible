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

    func testCacheKeepsItsSnapshotWhenTheStationReturns304() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try data()
        let document = try JSONDecoder().decode(SyncDocument.self, from: fixture)
        let transport = StubTransport([.init(status: 200, body: fixture), .init(status: 304, body: Data())])
        let station = ServerConnection(baseURL: URL(string: "https://station.example")!, token: "session")
        let store = InMemoryTokenStore(connection: station)
        let client = SoundsibleClient(transport: transport, tokenStore: store)
        let cache = CollectionCache(directory: directory, client: client)

        let first = try await cache.refresh(using: station, owner: "first-pairing").items(for: "all-tracks")
        let second = try await cache.refresh(using: station, owner: "first-pairing").items(for: "all-tracks")
        let reopened = CollectionCache(directory: directory, client: client)
        let freshProcess = await reopened.cached(owner: "first-pairing")?.items(for: "all-tracks")
        let otherPairing = await reopened.cached(owner: "other-pairing")

        XCTAssertEqual(second.items, first.items)
        XCTAssertEqual(freshProcess?.items, first.items)
        XCTAssertNil(otherPairing)
        XCTAssertEqual(transport.requests.last?.url?.query(), "cursor=\(document.cursor)")
    }
}
