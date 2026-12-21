import SoundsibleContract
import SoundsibleCore
import XCTest

final class TrackSelectionTests: XCTestCase {
    private func makeSong(_ id: String, itemID: String? = nil, playable: Bool = true) -> PlayableItem {
        PlayableItem(
            id: id,
            kind: "track",
            trackID: id,
            itemID: itemID ?? id,
            title: "Song \(id)",
            subtitle: "Artist",
            artist: "Artist",
            isPlayable: playable
        )
    }

    func testEnterToggleAndExit() {
        let first = makeSong("a")
        let second = makeSong("b")
        var selection = TrackSelection()

        XCTAssertFalse(selection.isActive)
        selection.enter(selecting: first)
        XCTAssertTrue(selection.isActive)
        XCTAssertTrue(selection.isSelected(first))
        XCTAssertEqual(selection.count, 1)

        selection.toggle(second)
        XCTAssertEqual(selection.count, 2)
        selection.toggle(first)
        XCTAssertFalse(selection.isSelected(first))
        XCTAssertEqual(selection.count, 1)

        selection.exit()
        XCTAssertFalse(selection.isActive)
        XCTAssertTrue(selection.isEmpty)
    }

    func testSelectAllSkipsUnplayableAndClearKeepsModeActive() {
        let a = makeSong("a")
        let b = makeSong("b", playable: false)
        let c = makeSong("c")
        var selection = TrackSelection()

        selection.selectAll([a, b, c])
        XCTAssertTrue(selection.isActive)
        XCTAssertEqual(selection.count, 2)
        XCTAssertTrue(selection.isSelected(a))
        XCTAssertFalse(selection.isSelected(b))
        XCTAssertTrue(selection.isSelected(c))

        selection.clear()
        XCTAssertTrue(selection.isActive)
        XCTAssertTrue(selection.isEmpty)
    }

    func testSelectedItemsSurviveSortAndFilterAndDeduplicateRefs() {
        let a = makeSong("file-1", itemID: "item-a")
        let duplicateA = makeSong("file-2", itemID: "item-a")
        let b = makeSong("file-3", itemID: "item-b")
        var selection = TrackSelection()
        selection.enter(selecting: a)
        selection.toggle(b)

        // Reordered list still resolves both selections in current display order.
        let ordered = selection.selectedItems(from: [b, a, duplicateA])
        XCTAssertEqual(ordered.map(\.itemID), ["item-b", "item-a"])

        let refs = selection.selectedRefs(from: [b, a, duplicateA]) { item in
            item.itemID.map { "item:\($0)" }
        }
        XCTAssertEqual(refs, ["item:item-b", "item:item-a"])
    }
}
