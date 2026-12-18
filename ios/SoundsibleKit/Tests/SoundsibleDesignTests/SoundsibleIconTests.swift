import Foundation
import Testing
@testable import SoundsibleDesign

@Suite struct SoundsibleIconTests {
    @Test func assetNamesAreUniqueAndPrefixed() {
        let names = SoundsibleIcon.allCases.map(\.assetName)
        #expect(Set(names).count == names.count)
        #expect(names.allSatisfy { $0.hasPrefix("icon-") })
    }

    @Test func aliasesPointAtCanonicalIcons() {
        #expect(SoundsibleIcon.back == .chevronLeft)
        #expect(SoundsibleIcon.save == .plus)
        #expect(SoundsibleIcon.bookmark == .pin)
    }

    @Test func coversTheCoreVerbs() {
        let have = Set(SoundsibleIcon.allCases.map(\.rawValue))
        #expect(have.isSuperset(of: ["play", "pauseFilled", "download", "heart", "search", "close", "more", "queueAdd", "check"]))
    }
}
