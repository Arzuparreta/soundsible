import SoundsibleCore
import XCTest

/// The same cases as the web's `dismissSwipe` tests, for a sheet leaving downwards.
final class DismissSwipeTests: XCTestCase {
    func testASlowLongDragDismisses() {
        var swipe = DismissSwipe()
        swipe.begin(enabled: true)
        swipe.move(dx: 0, dy: 10)
        XCTAssertTrue(swipe.isCaptured)
        XCTAssertEqual(swipe.move(dx: 4, dy: 90), 90)
        XCTAssertTrue(swipe.end(velocity: 20))
    }

    func testAShortSlowDragSettlesBack() {
        var swipe = DismissSwipe()
        swipe.begin(enabled: true)
        swipe.move(dx: 0, dy: 40)
        XCTAssertFalse(swipe.end(velocity: 100))
        XCTAssertEqual(swipe.offset, 0)
    }

    func testAShortFastFlickDismisses() {
        var swipe = DismissSwipe()
        swipe.begin(enabled: true)
        swipe.move(dx: 0, dy: 30)
        XCTAssertTrue(swipe.end(velocity: 900))
    }

    func testAFlickBelowTheFlickDistanceDoesNot() {
        var swipe = DismissSwipe()
        swipe.begin(enabled: true)
        swipe.move(dx: 0, dy: 20)
        XCTAssertFalse(swipe.end(velocity: 2_000))
    }

    func testAHorizontalDragBelongsToTheControlUnderIt() {
        var swipe = DismissSwipe()
        swipe.begin(enabled: true)
        swipe.move(dx: 12, dy: 3)
        XCTAssertFalse(swipe.isTracking)
        swipe.move(dx: 12, dy: 120)
        XCTAssertFalse(swipe.isCaptured)
        XCTAssertFalse(swipe.end(velocity: 2_000))
    }

    func testADiagonalDragWaitsForTheAxisBias() {
        var swipe = DismissSwipe()
        swipe.begin(enabled: true)
        swipe.move(dx: 5, dy: 6)
        XCTAssertFalse(swipe.isCaptured)
        swipe.move(dx: 5, dy: 9)
        XCTAssertTrue(swipe.isCaptured)
    }

    func testAnUpwardDragIsNotADismissal() {
        var swipe = DismissSwipe()
        swipe.begin(enabled: true)
        swipe.move(dx: 0, dy: -5)
        XCTAssertFalse(swipe.isTracking)
        swipe.move(dx: 0, dy: 200)
        XCTAssertFalse(swipe.end(velocity: 2_000))
    }

    func testOnceCapturedTheOffsetNeverGoesNegative() {
        var swipe = DismissSwipe()
        swipe.begin(enabled: true)
        swipe.move(dx: 0, dy: 30)
        XCTAssertEqual(swipe.move(dx: 0, dy: -40), 0)
        XCTAssertFalse(swipe.end(velocity: 0))
    }

    func testADisabledDragDoesNothing() {
        var swipe = DismissSwipe()
        swipe.begin(enabled: false)
        swipe.move(dx: 0, dy: 200)
        XCTAssertFalse(swipe.isCaptured)
        XCTAssertFalse(swipe.end(velocity: 2_000))
    }
}
