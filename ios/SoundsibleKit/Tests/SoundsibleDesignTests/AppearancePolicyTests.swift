import SoundsibleDesign
import XCTest

final class AppearancePolicyTests: XCTestCase {
    func testBuiltInModesDelegateOrForceTheScheme() {
        XCTAssertEqual(BuiltInColorMode.defaultMode, .system)
        XCTAssertNil(BuiltInColorMode.system.forcedScheme)
        XCTAssertEqual(BuiltInColorMode.light.forcedScheme, .light)
        XCTAssertEqual(BuiltInColorMode.dark.forcedScheme, .dark)
    }

    func testArtworkAccentRespectsFixedChoiceAndIncreasedContrast() {
        XCTAssertEqual(AccentSource.builtInDefault, .artwork)
        XCTAssertTrue(AccentSource.artwork.usesArtwork(highContrast: false))
        XCTAssertFalse(AccentSource.artwork.usesArtwork(highContrast: true))
        XCTAssertFalse(AccentSource.fixed.usesArtwork(highContrast: false))
        XCTAssertFalse(AccentSource.fixed.usesArtwork(highContrast: true))
    }
}
