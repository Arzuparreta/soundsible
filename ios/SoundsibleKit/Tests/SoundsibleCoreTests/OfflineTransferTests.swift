import Foundation
import XCTest
@testable import SoundsibleCore

final class OfflineTransferTests: XCTestCase {
    private func transfer(_ owners: Set<String> = ["playlist:One"]) -> OfflineTransfer {
        OfflineTransfer(trackID: "a", itemID: "item-a", mediaPath: "/api/v1/media/file:a",
                        title: "Track A", artist: "Artist", collections: owners)
    }

    func testLegacyIndexAndJournalDecodeWithoutDisplayOrRetryMetadata() throws {
        let index = Data("""
            [{"trackID":"a","filename":"a.mp3","byteSize":100,"downloadedAt":0,"pinnedBy":["playlist:One"]}]
            """.utf8)
        let pending = Data("""
            {"attempt":{"trackID":"a","itemID":"item-a","collections":["playlist:One"]}}
            """.utf8)
        let library = OfflineLibrary(tracks: try JSONDecoder().decode([OfflineTrack].self, from: index))
        let transfers = try JSONDecoder().decode([String: OfflineTransfer].self, from: pending)

        XCTAssertEqual(library.usedBytes, 100)
        XCTAssertEqual(library.filename(for: "a"), "a.mp3")
        XCTAssertNil(library.tracks["a"]?.title)
        XCTAssertEqual(transfers["attempt"]?.collections, ["playlist:One"])
        XCTAssertNil(transfers["attempt"]?.mediaPath)
        XCTAssertNil(transfers["attempt"]?.failed)
    }

    func testRelaunchRetainsRunningAndFailedAttemptsAndRecognisesCommittedCopy() throws {
        var library = OfflineLibrary()
        library.store(trackID: "a", filename: "committed.mp3", byteSize: 10, collectionID: "playlist:One")
        var previouslyFailed = transfer()
        previouslyFailed.failed = true
        var transfers = ["committed": transfer(), "missing": transfer(), "attached": transfer(),
                         "failed": previouslyFailed]

        OfflineTransfer.reconcile(&transfers, known: Set(transfers.keys), attached: ["attached"], library: library)
        XCTAssertNil(transfers["committed"])
        XCTAssertNil(transfers["attached"]?.failed)
        XCTAssertEqual(transfers["missing"]?.failed, true)
        XCTAssertEqual(transfers["failed"], previouslyFailed)

        let restored = try JSONDecoder().decode(
            [String: OfflineTransfer].self, from: JSONEncoder().encode(transfers)
        )
        XCTAssertEqual(restored, transfers)
    }

    func testReattachmentDoesNotRestoreCancelledAttemptOrMarkReplacementFailed() {
        let knownBeforeQuery: Set<String> = ["cancelled", "attempt-before-retry"]
        var current = ["new-retry": transfer(), "download-added-after-query": transfer()]
        let expected = current

        OfflineTransfer.reconcile(&current, known: knownBeforeQuery, attached: ["cancelled"], library: OfflineLibrary())

        XCTAssertEqual(current, expected)
    }

    func testSharedTransferMustBeReleasedByEachCollection() {
        var shared = transfer(["playlist:One", "playlist:Two"])
        XCTAssertFalse(OfflineTransfer.permitsIndividualRemoval(owners: shared.collections))
        XCTAssertFalse(shared.release("playlist:One"))
        XCTAssertTrue(OfflineTransfer.permitsIndividualRemoval(owners: shared.collections))
        XCTAssertTrue(shared.release("playlist:Two"))
    }
}
