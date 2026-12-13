import Foundation
import XCTest
@testable import SoundsibleContract

final class DjContractTests: XCTestCase {
    func testDjExamplesDecodeCleanly() throws {
        let decoder = JSONDecoder()

        let plan = try decoder.decode(DjPlanResponse.self, from: contractExample("dj-plan.json"))
        guard case let .djRouteResponse(route) = plan else {
            return XCTFail("Expected DjRouteResponse in dj-plan.json")
        }
        XCTAssertFalse(route.items.isEmpty)

        let place = try decoder.decode(DjPlacementResponse.self, from: contractExample("dj-place.json"))
        XCTAssertFalse(place.items.isEmpty)

        let repair = try decoder.decode(DjRepairResponse.self, from: contractExample("dj-repair.json"))
        XCTAssertFalse(repair.items.isEmpty)

        let transition = try decoder.decode(DjTransitionResponse.self, from: contractExample("dj-transition.json"))
        XCTAssertGreaterThan(transition.transition.overlapSeconds, 0)
    }
}
