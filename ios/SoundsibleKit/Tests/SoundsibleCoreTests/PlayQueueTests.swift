import XCTest
@testable import SoundsibleCore

private func track(_ id: String) -> PlayableItem {
    PlayableItem(
        id: id,
        kind: "track",
        trackID: id,
        title: id.uppercased(),
        streamURL: "/api/static/stream/\(id)",
        isPlayable: true
    )
}

private func collection(_ id: String) -> PlayableItem {
    PlayableItem(id: id, kind: "collection", title: id, isBrowsable: true, isPlayable: false)
}

final class PlayQueueTests: XCTestCase {
    func testQueueKeepsOnlyPlayableItems() {
        let queue = PlayQueue(items: [collection("playlists"), track("a"), collection("radio"), track("b")])

        XCTAssertEqual(queue.items.map(\.id), ["a", "b"])
        XCTAssertEqual(queue.current?.id, "a")
    }

    func testEmptyQueueHasNoCurrent() {
        let queue = PlayQueue(items: [collection("playlists")])

        XCTAssertTrue(queue.isEmpty)
        XCTAssertNil(queue.current)
        XCTAssertNil(queue.upNext)
    }

    func testStartIndexOutOfRangeFallsBackToFirst() {
        let queue = PlayQueue(items: [track("a"), track("b")], startIndex: 9)

        XCTAssertEqual(queue.current?.id, "a")
    }

    func testReplacingContextKeepsPendingRequestOccurrences() {
        var queue = PlayQueue(items: [track("old"), track("old-next")])
        queue.addRequests([track("request"), track("request")])
        queue.appendGenerated([track("radio")])
        let requests = queue.upcoming.filter { $0.lane == .manual }

        queue.replaceContext(with: [track("before"), track("selected"), track("after")], startingAt: 1)

        XCTAssertEqual(queue.current?.id, "selected")
        XCTAssertEqual(queue.upcoming.filter { $0.lane == .manual }, requests)
        XCTAssertEqual(queue.upcoming.map(\.item.id), ["request", "request", "after"])
    }

    // MARK: - Advancing

    func testSkipForwardStopsAtTheEndWithoutRepeat() {
        var queue = PlayQueue(items: [track("a"), track("b")])

        XCTAssertEqual(queue.skipForward()?.id, "b")
        XCTAssertNil(queue.skipForward())
        XCTAssertEqual(queue.current?.id, "b", "Falling off the end must not clear the player")
    }

    func testRepeatAllWrapsAround() {
        var queue = PlayQueue(items: [track("a"), track("b")], repeatMode: .all)
        queue.jump(to: 1)

        XCTAssertEqual(queue.skipForward()?.id, "a")
    }

    func testRepeatOneRepliesOnlyWhenPlaybackEnds() {
        var queue = PlayQueue(items: [track("a"), track("b")], repeatMode: .one)

        XCTAssertEqual(queue.advanceAfterPlaybackEnded()?.id, "a")
        XCTAssertEqual(
            queue.skipForward()?.id,
            "b",
            "Pressing next is an explicit instruction and outranks repeat-one"
        )
    }

    func testUpNextDoesNotMoveTheQueue() {
        var queue = PlayQueue(items: [track("a"), track("b")])

        XCTAssertEqual(queue.upNext?.id, "b")
        XCTAssertEqual(queue.current?.id, "a")

        queue.repeatMode = .off
        queue.jump(to: 1)
        XCTAssertNil(queue.upNext)
    }

    // MARK: - Previous

    func testSkipBackwardRestartsTrackPastThreeSeconds() {
        var queue = PlayQueue(items: [track("a"), track("b")])
        queue.jump(to: 1)

        XCTAssertEqual(queue.skipBackward(positionSec: 12)?.id, "b")
        XCTAssertEqual(queue.skipBackward(positionSec: 1)?.id, "a")
    }

    func testSkipBackwardAtStartStaysUnlessRepeatingAll() {
        var queue = PlayQueue(items: [track("a"), track("b")])
        XCTAssertEqual(queue.skipBackward()?.id, "a")

        queue.repeatMode = .all
        XCTAssertEqual(queue.skipBackward()?.id, "b")
    }

    // MARK: - Editing

    func testPlayNextInsertsAfterCurrentPreservingOrder() {
        var queue = PlayQueue(items: [track("a"), track("b")])
        queue.playNext([track("x"), track("y")])

        XCTAssertEqual(queue.items.map(\.id), ["a", "x", "y", "b"])
        XCTAssertEqual(queue.current?.id, "a")
    }

    func testRemovingBeforeCurrentKeepsTheSameTrackPlaying() {
        var queue = PlayQueue(items: [track("a"), track("b"), track("c")])
        queue.jump(to: 2)

        queue.remove(at: 0)

        XCTAssertEqual(queue.current?.id, "c")
    }

    func testRemovingCurrentMovesToWhatTookItsPlace() {
        var queue = PlayQueue(items: [track("a"), track("b"), track("c")])
        queue.jump(to: 1)

        queue.remove(at: 1)

        XCTAssertEqual(queue.current?.id, "c")
    }

    func testRemovingLastRemainingClearsCurrent() {
        var queue = PlayQueue(items: [track("a")])
        queue.remove(at: 0)

        XCTAssertNil(queue.current)
        XCTAssertTrue(queue.isEmpty)
    }

    func testAppendStartsPlaybackOnAPreviouslyEmptyQueue() {
        var queue = PlayQueue()
        XCTAssertNil(queue.current)

        queue.append(contentsOf: [track("a")])

        XCTAssertEqual(queue.current?.id, "a")
    }

    func testAutoplayPlansFromTheTailAndKeepsExplicitOccurrences() throws {
        var queue = PlayQueue(items: [track("now"), track("album")])
        queue.addRequests([track("request")])
        let first = try XCTUnwrap(queue.autoplayPlanRequest)
        XCTAssertEqual(first.ref, "item:album")
        XCTAssertEqual(first.intent, .autoplay)
        XCTAssertEqual(first.exclude, ["item:now", "item:request", "item:album"])
        XCTAssertEqual(first.limit, 8)

        let explicit = queue.upcoming.map(\.id)
        queue.appendGenerated([track("similar")], from: .autoplay)
        XCTAssertEqual(queue.upcoming.compactMap(\.section), [.requests, .collection, .autoplay])
        XCTAssertEqual(queue.autoplayPlanRequest?.ref, "item:similar")
        XCTAssertEqual(queue.autoplayPlanRequest?.limit, 7)
        queue.clearAutoplay()
        XCTAssertEqual(queue.upcoming.map(\.id), explicit)
        XCTAssertEqual(queue.current?.id, "now")
    }

    func testAutoplayKeepsTheSoundingOccurrenceAndDoesNotRunDuringRadioOrRepeat() throws {
        var queue = PlayQueue(items: [track("now")])
        queue.appendGenerated([track("similar"), track("remaining")], from: .autoplay)
        XCTAssertEqual(queue.advanceAfterPlaybackEnded()?.id, "similar")
        let sounding = try XCTUnwrap(queue.currentOccurrence)
        queue.clearAutoplay()
        XCTAssertEqual(queue.currentOccurrence, sounding)
        XCTAssertTrue(queue.upcoming.isEmpty)

        queue.repeatMode = .all
        XCTAssertNil(queue.autoplayPlanRequest)
        queue.repeatMode = .off
        queue.appendGenerated([track("radio")])
        XCTAssertNil(queue.autoplayPlanRequest)
        queue.clearAutoplay()
        XCTAssertEqual(queue.upcoming.first?.section, .radio)
    }

    func testAutoplayWaitsForShortMusicQueues() {
        var queue = PlayQueue(items: [track("a"), track("b"), track("c"), track("d")])
        XCTAssertNil(queue.autoplayPlanRequest)
        queue.skipForward()
        XCTAssertEqual(queue.autoplayPlanRequest?.ref, "item:d")

        let episode = PlayableItem(id: "episode:1", kind: "podcast_episode", title: "Episode", isPlayable: true)
        queue.playNext([episode])
        XCTAssertNil(queue.autoplayPlanRequest)
        queue.skipForward()
        XCTAssertNil(queue.autoplayPlanRequest)
    }

    func testReplacingRadioKeepsRequestsContextAndTheCurrentOccurrence() {
        var queue = PlayQueue(items: [track("seed"), track("album")])
        let currentID = queue.currentOccurrence?.id
        queue.appendGenerated([track("first-radio")])
        queue.addRequests([track("same"), track("same")])
        queue.playNext([track("next")])
        queue.replaceGenerated(with: [track("new-radio")])

        XCTAssertEqual(queue.currentOccurrence?.id, currentID)
        XCTAssertEqual(queue.upcoming.map(\.lane), [.manual, .manual, .manual, .context, .generated])
        XCTAssertEqual(queue.upcoming.map(\.item.id), ["next", "same", "same", "album", "new-radio"])
        XCTAssertEqual(Set(queue.entries.map(\.id)).count, 6)
    }

    func testStoppingRadioWhilePlayingARecommendationKeepsThatOccurrence() {
        var queue = PlayQueue(items: [track("seed")])
        queue.appendGenerated([track("one"), track("two")])
        _ = queue.skipForward()
        let playing = queue.currentOccurrence

        queue.replaceGenerated(with: [])

        XCTAssertEqual(queue.currentOccurrence, playing)
        XCTAssertNil(queue.upNext)
    }

    func testEditsAddressOneOccurrenceAndStayInItsLane() throws {
        var queue = PlayQueue(items: [track("playing"), track("context")])
        queue.addRequests([track("duplicate"), track("duplicate"), track("other")])
        let upcoming = queue.upcoming
        guard upcoming.count == 4 else { return XCTFail("Expected three requests and a context item") }
        let first = upcoming[0]
        let second = upcoming[1]
        let third = upcoming[2]
        let context = upcoming[3]
        let current = try XCTUnwrap(queue.currentOccurrence)

        XCTAssertFalse(queue.swapUpcoming(first.id, third.id), "Stale neighbours cannot move a row")
        XCTAssertFalse(queue.swapUpcoming(third.id, context.id))
        XCTAssertTrue(queue.swapUpcoming(first.id, second.id))
        XCTAssertEqual(queue.nextOccurrence, second)
        XCTAssertTrue(queue.removeUpcoming(first.id))
        queue.skipForward()
        XCTAssertFalse(queue.removeUpcoming(second.id))
        XCTAssertFalse(queue.removeUpcoming(current.id))
        XCTAssertEqual(queue.currentOccurrence, second)
        XCTAssertEqual(queue.upcoming, [third, context])
    }

    func testClearingRequestsAndRemovingCollectionLeaveCurrentAndRadioAlone() {
        var queue = PlayQueue(repeatMode: .all)
        queue.replaceContext(with: [track("playing"), track("album")], startingAt: 0, title: "Record")
        queue.playNext([track("request")])
        queue.appendGenerated([track("radio")])
        let current = queue.currentOccurrence
        let radio = queue.upcoming.last

        queue.clearRequests()

        XCTAssertEqual(queue.contextTitle, "Record")
        XCTAssertEqual(queue.upcoming.map(\.item.id), ["album", "radio"])
        queue.playNext([track("another request")])

        queue.removeContext()

        XCTAssertEqual(queue.repeatMode, .off)
        XCTAssertNil(queue.contextTitle)
        XCTAssertEqual(queue.currentOccurrence, current)
        XCTAssertEqual(queue.upcoming.map(\.lane), [.manual, .generated])
        XCTAssertEqual(queue.upcoming.last, radio)
    }

    func testPlayingUpcomingOccurrencePreservesTheRestOfTheProgram() throws {
        var queue = PlayQueue(items: [track("playing"), track("context")])
        queue.addRequests([track("request")])
        queue.appendGenerated([track("radio"), track("radio")])
        queue.setShuffled(true)
        let original = queue.upcoming
        let selected = try XCTUnwrap(original.last)
        let currentID = try XCTUnwrap(queue.currentOccurrence?.id)

        XCTAssertFalse(queue.playUpcoming(currentID))
        XCTAssertTrue(queue.playUpcoming(selected.id))
        XCTAssertEqual(queue.currentOccurrence, selected)
        XCTAssertEqual(queue.upcoming, Array(original.dropLast()))
        XCTAssertEqual(queue.skipForward()?.id, "request")
    }

    func testRepeatAllStartsANewCollectionPassWithoutReplayingRequests() {
        var queue = PlayQueue(items: [track("a"), track("b")], repeatMode: .all)
        queue.playNext([track("request")])
        queue.setShuffled(true)

        XCTAssertEqual(queue.skipForward()?.id, "request")
        XCTAssertEqual(queue.skipForward()?.id, "b")
        XCTAssertEqual(queue.nextOccurrence?.item.id, "a")
        XCTAssertEqual(queue.skipForward()?.id, "a")
        XCTAssertEqual(queue.skipForward()?.id, "b")
    }

    // MARK: - Shuffle

    func testShuffledContextStartsAtSelectedSongAndKeepsEveryDisplayedCandidate() {
        var queue = PlayQueue(items: [track("previous")])
        queue.addRequests([track("request")])
        queue.replaceContext(with: [track("first"), track("chosen"), track("last")], startingAt: 1, shuffled: true)

        XCTAssertTrue(queue.isShuffled)
        XCTAssertEqual(queue.current?.id, "chosen")
        XCTAssertEqual(queue.upNext?.id, "request")
        XCTAssertEqual(Set(queue.upcoming.dropFirst().map { $0.item.id }), ["first", "last"])
        XCTAssertEqual(queue.entries.filter { $0.lane == .context }.map { $0.item.id }, ["first", "chosen", "last"])
    }

    func testShuffleKeepsTheVisibleOrderAndTheCurrentTrack() {
        var queue = PlayQueue(items: (0..<25).map { track("t\($0)") })
        queue.jump(to: 7)

        queue.setShuffled(true)

        XCTAssertEqual(queue.items.map(\.id), (0..<25).map { "t\($0)" })
        XCTAssertEqual(queue.current?.id, "t7", "Shuffling must not restart the current track")
    }

    func testShuffleVisitsEveryTrackExactlyOnce() {
        var queue = PlayQueue(items: (0..<25).map { track("t\($0)") })
        queue.setShuffled(true)

        var seen = [queue.current!.id]
        while let next = queue.skipForward() {
            seen.append(next.id)
        }

        XCTAssertEqual(seen.count, 25)
        XCTAssertEqual(Set(seen).count, 25, "A shuffled pass must not repeat or drop a track")
    }

    func testShuffleWithRepeatAllWrapsToTheStartOfTheShuffledWalk() {
        var queue = PlayQueue(items: (0..<5).map { track("t\($0)") }, repeatMode: .all)
        queue.setShuffled(true)
        let first = queue.current!.id

        for _ in 0..<4 { _ = queue.skipForward() }

        XCTAssertEqual(queue.skipForward()?.id, first)
    }

    func testTurningShuffleOffRestoresLinearOrderFromCurrent() {
        var queue = PlayQueue(items: (0..<10).map { track("t\($0)") })
        queue.setShuffled(true)
        queue.setShuffled(false)
        queue.jump(to: 3)

        XCTAssertEqual(queue.skipForward()?.id, "t4")
    }

    func testAppendingWhileShuffledStillReachesTheNewTracks() {
        var queue = PlayQueue(items: (0..<3).map { track("t\($0)") })
        queue.setShuffled(true)
        queue.append(contentsOf: [track("new1"), track("new2")])

        var seen = [queue.current!.id]
        while let next = queue.skipForward() { seen.append(next.id) }

        XCTAssertEqual(Set(seen).count, 5)
        XCTAssertTrue(seen.contains("new1"))
        XCTAssertTrue(seen.contains("new2"))
    }

    func testShuffleOnlyAffectsUpcomingContextAndDoesNotReplayHeardEntries() throws {
        var queue = PlayQueue(items: [track("a"), track("b"), track("c"), track("d")], startIndex: 1)
        queue.addRequests([track("first"), track("second")])
        queue.appendGenerated([track("radio")])
        queue.setShuffled(true)
        XCTAssertFalse(queue.upcoming.contains { $0.item.id == "a" })
        let requests = queue.upcoming.prefix(2)
        let first = try XCTUnwrap(requests.first)
        let second = try XCTUnwrap(requests.last)
        XCTAssertTrue(queue.swapUpcoming(first.id, second.id))
        XCTAssertEqual(queue.skipForward()?.id, "second")
        XCTAssertEqual(queue.skipForward()?.id, "first")
        let played = try XCTUnwrap(queue.skipForward()?.id)

        queue.setShuffled(false)

        XCTAssertEqual(queue.current?.id, played)
        XCTAssertEqual(queue.upcoming.map(\.item.id), [played == "c" ? "d" : "c", "radio"])
        XCTAssertEqual(queue.skipBackward()?.id, "first")
    }
}
