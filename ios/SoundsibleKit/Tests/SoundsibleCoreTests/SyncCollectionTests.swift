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

        let first = try await cache.refresh(using: station).items(for: "all-tracks")
        let second = try await cache.refresh(using: station).items(for: "all-tracks")
        let freshProcess = await CollectionCache(directory: directory, client: client).cached()?.items(for: "all-tracks")

        XCTAssertEqual(second.items, first.items)
        XCTAssertEqual(freshProcess?.items, first.items)
        XCTAssertEqual(transport.requests.last?.url?.query(), "cursor=\(document.cursor)")
    }
}
