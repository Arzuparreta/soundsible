import SoundsibleDesign
import XCTest

final class CoverGradientTests: XCTestCase {
    func testPlaceholderGradientIsDeterministicAndDistinctPerSeed() {
        let first = CoverGradientStops.placeholder(seed: "track-1")
        let again = CoverGradientStops.placeholder(seed: "track-1")
        let second = CoverGradientStops.placeholder(seed: "track-2")

        XCTAssertEqual(first, again)
        XCTAssertNotEqual(first, second)
    }

    func testAtmosphericWashRespectsReduceTransparency() {
        let accent = SRGBColor(120, 220, 202)
        let canvas = SRGBColor(12, 12, 14)

        let normal = CoverGradientStops.atmosphericWash(accent: accent, canvas: canvas, isDark: true, reduceTransparency: false)
        XCTAssertNotEqual(normal.leading, canvas)
        XCTAssertEqual(normal.trailing, canvas)

        let reduced = CoverGradientStops.atmosphericWash(accent: accent, canvas: canvas, isDark: true, reduceTransparency: true)
        XCTAssertEqual(reduced.leading, canvas)
        XCTAssertEqual(reduced.trailing, canvas)
    }
}
