import Foundation
import SoundsibleContract
import XCTest
@testable import SoundsibleCore

final class CollectionCacheTests: XCTestCase {
    func testMigratesLegacyCollectionFileAndPreservesCursor() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("CollectionCacheTests-\(UUID().uuidString)")
        let legacyDir = root.appendingPathComponent("Caches")
        let appSupportDir = root.appendingPathComponent("ApplicationSupport")
        try fm.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let legacyPayload = #"""
        {
          "owner": "owner-a",
          "formatRevision": 1,
          "document": {
            "v": 1,
            "cursor": "cur-42",
            "revision": 5,
            "library_revision": 2,
            "items": [],
            "files": [],
            "playlists": [],
            "shows": [],
            "saved": [],
            "saved_entities": [],
            "settings": {}
          }
        }
        """#
        let legacyFile = legacyDir.appendingPathComponent("collection.json")
        try Data(legacyPayload.utf8).write(to: legacyFile)

        let station = ServerConnection(baseURL: URL(string: "https://station.example")!, token: "tok")
        let client = SoundsibleClient(transport: StubTransport(status: 304, json: ""), tokenStore: InMemoryTokenStore(connection: station))
        let cache = CollectionCache(directory: appSupportDir, legacyDirectory: legacyDir, client: client)

        let loaded = await cache.cached(owner: "owner-a")
        XCTAssertNotNil(loaded)
        let cursor = await cache.currentCursor
        XCTAssertEqual(cursor, "cur-42")
        XCTAssertTrue(fm.fileExists(atPath: appSupportDir.appendingPathComponent("collection.json").path))
        XCTAssertFalse(fm.fileExists(atPath: legacyFile.path))

        await cache.remove()
        XCTAssertFalse(fm.fileExists(atPath: appSupportDir.appendingPathComponent("collection.json").path))
    }
}
