import XCTest
@testable import SoundsibleCore

private func track(_ id: String) -> PlayableItem {
    PlayableItem(id: id, kind: "track", trackID: id, title: id, isPlayable: true)
}

final class OfflineLibraryTests: XCTestCase {
    func testPinReportsOnlyWhatIsMissing() {
        var library = OfflineLibrary()
        library.store(trackID: "a", filename: "a.mp3", byteSize: 100, collectionID: "playlist:One")

        let missing = library.pin(collectionID: "playlist:Two", items: [track("a"), track("b")])

        XCTAssertEqual(missing.map(\.id), ["b"])
        XCTAssertTrue(library.isAvailableOffline("a"))
    }

    func testATrackSurvivesUntilTheLastCollectionLetsGo() {
        var library = OfflineLibrary()
        library.store(trackID: "a", filename: "a.mp3", byteSize: 100, collectionID: "playlist:One")
        library.store(trackID: "a", filename: "a.mp3", byteSize: 100, collectionID: "playlist:Two")

        let firstRelease = library.unpin(collectionID: "playlist:One")
        XCTAssertTrue(firstRelease.isEmpty)
        XCTAssertTrue(library.isAvailableOffline("a"))

        let secondRelease = library.unpin(collectionID: "playlist:Two")
        XCTAssertEqual(secondRelease.map(\.trackID), ["a"])
        XCTAssertFalse(library.isAvailableOffline("a"))
    }

    func testUsedBytesCountsEveryHeldTrackOnce() {
        var library = OfflineLibrary()
        library.store(trackID: "a", filename: "a.mp3", byteSize: 100, collectionID: "one")
        library.store(trackID: "a", filename: "a.mp3", byteSize: 100, collectionID: "two")
        library.store(trackID: "b", filename: "b.mp3", byteSize: 50, collectionID: "one")

        XCTAssertEqual(library.usedBytes, 150)
    }

    // MARK: - Budget

    func testEvictionRemovesLeastRecentlyTouchedFirst() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        var library = OfflineLibrary(
            tracks: [
                OfflineTrack(
                    trackID: "old", filename: "old.mp3", byteSize: 100,
                    downloadedAt: now, lastPlayedAt: now.addingTimeInterval(-500)
                ),
                OfflineTrack(
                    trackID: "fresh", filename: "fresh.mp3", byteSize: 100,
                    downloadedAt: now, lastPlayedAt: now
                ),
            ],
            byteBudget: 150
        )

        let evicted = library.evictToFitBudget(now: now)

        XCTAssertEqual(evicted.map(\.trackID), ["old"])
        XCTAssertTrue(library.isAvailableOffline("fresh"))
    }

    func testNeverPlayedTracksAreRankedByDownloadDate() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        var library = OfflineLibrary(
            tracks: [
                OfflineTrack(trackID: "older", filename: "1", byteSize: 100, downloadedAt: now.addingTimeInterval(-900)),
                OfflineTrack(trackID: "newer", filename: "2", byteSize: 100, downloadedAt: now),
            ],
            byteBudget: 100
        )

        XCTAssertEqual(library.evictToFitBudget(now: now).map(\.trackID), ["older"])
    }

    func testPinnedTracksAreNeverEvicted() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        var library = OfflineLibrary(
            tracks: [
                OfflineTrack(
                    trackID: "pinned", filename: "1", byteSize: 500,
                    downloadedAt: now.addingTimeInterval(-10_000),
                    pinnedBy: ["playlist:Road"]
                ),
            ],
            byteBudget: 10
        )

        XCTAssertTrue(library.evictToFitBudget(now: now).isEmpty)
        XCTAssertTrue(
            library.isAvailableOffline("pinned"),
            "Deleting what somebody explicitly asked to keep offline breaks the feature"
        )
    }

    func testNoBudgetMeansNoEviction() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        var library = OfflineLibrary(
            tracks: [OfflineTrack(trackID: "a", filename: "1", byteSize: 10_000_000, downloadedAt: now)]
        )

        XCTAssertTrue(library.evictToFitBudget(now: now).isEmpty)
    }

    func testEvictionStopsAsSoonAsItFits() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        var library = OfflineLibrary(
            tracks: (0..<5).map {
                OfflineTrack(
                    trackID: "t\($0)", filename: "\($0)", byteSize: 100,
                    downloadedAt: now.addingTimeInterval(Double($0))
                )
            },
            byteBudget: 300
        )

        let evicted = library.evictToFitBudget(now: now)

        XCTAssertEqual(evicted.map(\.trackID), ["t0", "t1"])
        XCTAssertEqual(library.usedBytes, 300)
    }

    func testMarkPlayedProtectsARecentlyHeardTrack() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        var library = OfflineLibrary(
            tracks: [
                OfflineTrack(trackID: "a", filename: "1", byteSize: 100, downloadedAt: now.addingTimeInterval(-900)),
                OfflineTrack(trackID: "b", filename: "2", byteSize: 100, downloadedAt: now.addingTimeInterval(-800)),
            ],
            byteBudget: 100
        )
        library.markPlayed("a", at: now)

        XCTAssertEqual(library.evictToFitBudget(now: now).map(\.trackID), ["b"])
    }

    func testEmptyItemIDNeverMatchesUnrelatedTracks() {
        var library = OfflineLibrary()
        library.store(
            trackID: "track-a",
            itemID: "",
            filename: "a.mp3",
            byteSize: 100,
            collectionID: "track:track-a"
        )
        let first = PlayableItem(id: "track-a", kind: "track", trackID: "track-a", itemID: "", title: "A", isPlayable: true)
        let second = PlayableItem(id: "track-b", kind: "track", trackID: "track-b", itemID: "", title: "B", isPlayable: true)

        XCTAssertEqual(library.heldTrackID(for: first), "track-a")
        XCTAssertNil(library.heldTrackID(for: second))
    }

    func testSingleTrackPinOnlyRequestsThatTrack() {
        var library = OfflineLibrary()
        let first = PlayableItem(id: "item-a", kind: "track", trackID: "track-a", itemID: "item-a", title: "A", isPlayable: true)
        let second = PlayableItem(id: "item-b", kind: "track", trackID: "track-b", itemID: "item-b", title: "B", isPlayable: true)

        let missing = library.pin(collectionID: "track:track-a", items: [first])
        XCTAssertEqual(missing, [first])

        library.store(trackID: "track-a", itemID: "item-a", filename: "a.mp3", byteSize: 100, collectionID: "track:track-a")
        XCTAssertEqual(library.heldTrackID(for: first), "track-a")
        XCTAssertNil(library.heldTrackID(for: second))
    }

    func testResolvedTrackIDSupportsPlayablePageCardsAndEpisodes() {
        let card = PlayableItem(
            id: "catalog_track:abc",
            kind: "playable",
            itemID: "item-1",
            title: "Song",
            streamURL: "/api/v1/media/item:item-1",
            isPlayable: true
        )
        let episode = PlayableItem(
            id: "episode:ep-1",
            kind: "podcast_episode",
            title: "Episode",
            streamURL: "/api/v1/media/episode:ep-1",
            isPlayable: true
        )

        XCTAssertEqual(OfflineLibrary.resolvedTrackID(for: card), "item-1")
        XCTAssertEqual(OfflineLibrary.resolvedTrackID(for: episode), "episode:ep-1")
        var library = OfflineLibrary()
        XCTAssertEqual(library.pin(collectionID: "track:item-1", items: [card]), [card])
        XCTAssertEqual(library.pin(collectionID: "track:episode:ep-1", items: [episode]), [episode])

        library.store(trackID: "item-1", itemID: "item-1", filename: "item-1.m4a", byteSize: 100, collectionID: "track:item-1")
        library.store(trackID: "episode:ep-1", filename: "ep-1.mp3", byteSize: 200, collectionID: "track:episode:ep-1")
        XCTAssertEqual(library.heldTrackID(for: card), "item-1")
        XCTAssertEqual(library.heldTrackID(for: episode), "episode:ep-1")
    }

    func testUnpinningSingleTrackOrCollectionPreservesSharedPinnedTrack() {
        var library = OfflineLibrary()
        library.store(trackID: "a", filename: "a.mp3", byteSize: 100, collectionID: "playlist:One")
        library.store(trackID: "a", filename: "a.mp3", byteSize: 100, collectionID: "track:a")

        XCTAssertTrue(library.unpin(collectionID: "track:a").isEmpty)
        XCTAssertTrue(library.isAvailableOffline("a"))

        let orphaned = library.unpin(collectionID: "playlist:One")
        XCTAssertEqual(orphaned.map(\.trackID), ["a"])
        XCTAssertFalse(library.isAvailableOffline("a"))
    }
}
