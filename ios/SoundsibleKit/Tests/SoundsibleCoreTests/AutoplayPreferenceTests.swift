import SoundsibleCore
import XCTest

final class AutoplayPreferenceTests: XCTestCase {
    func testSavingAndRefreshingTheDefaultLeavesCurrentPlaybackAlone() {
        var preference = AutoplayPreference()
        preference.loadDefault(true, hasPlayback: false)
        preference.beginPlayback()

        preference.saveDefault(false, hasPlayback: true)
        XCTAssertEqual(preference.accountDefault, false)
        XCTAssertTrue(preference.isEnabled)

        preference.beginPlayback()
        XCTAssertFalse(preference.isEnabled)
        preference.loadDefault(true, hasPlayback: true)
        XCTAssertFalse(preference.isEnabled)

        preference.beginPlayback()
        XCTAssertTrue(preference.isEnabled)
    }

    func testUpNextOverrideTakesPrecedenceThroughTheInitialReadAndSave() {
        var preference = AutoplayPreference()
        preference.beginPlayback()
        preference.setOverride(false)
        preference.loadDefault(true, hasPlayback: true)
        XCTAssertFalse(preference.isEnabled)

        preference.setOverride(true)
        preference.saveDefault(false, hasPlayback: true)
        XCTAssertTrue(preference.isEnabled)

        preference.beginPlayback()
        XCTAssertFalse(preference.isEnabled)
    }
}
