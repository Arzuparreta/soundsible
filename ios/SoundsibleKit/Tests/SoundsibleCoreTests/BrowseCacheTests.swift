import XCTest
@testable import SoundsibleCore

final class BrowseCacheTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("browse-cache-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func response(_ ids: [String], title: String? = nil) -> PlayableItemsResponse {
        let data = Data("""
        {"title":\(title.map { "\"\($0)\"" } ?? "null"),"items":[\(ids.map {
            #"{"id":"\#($0)","kind":"track","track_id":"\#($0)","title":"\#($0)","stream_url":"/api/static/stream/\#($0)","is_playable":true}"#
        }.joined(separator: ","))],"status":"ok"}
        """.utf8)
        return try! JSONDecoder().decode(PlayableItemsResponse.self, from: data)
    }

    func testANodeComesBackAsItWasSaved() {
        let cache = BrowseCache(directory: directory)
        let saved = response(["a", "b"], title: "Road")

        cache.save(saved, for: "playlist:Road%20Trip")

        XCTAssertEqual(cache.load("playlist:Road%20Trip"), saved)
    }

    func testTheRootAndEachNodeAreKeptApart() {
        let cache = BrowseCache(directory: directory)
        cache.save(response(["home"]), for: nil)
        cache.save(response(["one"]), for: "playlist:a/b")
        cache.save(response(["two"]), for: "playlist:a_b")

        XCTAssertEqual(cache.load(nil)?.items.map(\.id), ["home"])
        XCTAssertEqual(cache.load("playlist:a/b")?.items.map(\.id), ["one"])
        XCTAssertEqual(cache.load("playlist:a_b")?.items.map(\.id), ["two"])
        XCTAssertNil(cache.load("favourites"))
    }

    func testAnIdLongerThanAFileNameStillHasAFile() {
        let cache = BrowseCache(directory: directory)
        let id = "playlist:" + String(repeating: "ñ", count: 400)

        cache.save(response(["x"]), for: id)

        XCTAssertEqual(cache.load(id)?.items.map(\.id), ["x"])
    }

    func testRemovingEverythingForgetsEveryNode() {
        let cache = BrowseCache(directory: directory)
        cache.save(response(["a"]), for: nil)

        cache.removeAll()

        XCTAssertNil(cache.load(nil))
    }
}
