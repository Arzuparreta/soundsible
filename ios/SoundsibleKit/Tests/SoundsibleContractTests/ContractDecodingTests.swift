import Foundation
import XCTest
@testable import SoundsibleContract

/// The repository's `shared/contracts` directory, found from this file.
let contractsDirectory: URL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // SoundsibleContractTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // SoundsibleKit
    .deletingLastPathComponent()  // ios
    .deletingLastPathComponent()  // repository
    .appendingPathComponent("shared/contracts")

func contractExample(_ name: String) throws -> Data {
    try Data(contentsOf: contractsDirectory.appendingPathComponent("api/examples/\(name)"))
}

/// The examples the engine's tests hold to the schema decode into the generated
/// types: the Swift side of the same contract.
final class ContractDecodingTests: XCTestCase {
    func testThePlanExampleDecodes() throws {
        let response = try JSONDecoder().decode(DjPlanResponse.self, from: contractExample("dj-plan.json"))
        guard case let .djRouteResponse(route) = response else {
            return XCTFail("The v6 plan example is a route response")
        }
        XCTAssertFalse(route.items.isEmpty)
    }

    func testThePlacementRepairAndTransitionExamplesDecode() throws {
        _ = try JSONDecoder().decode(DjPlacementResponse.self, from: contractExample("dj-place.json"))
        _ = try JSONDecoder().decode(DjRepairResponse.self, from: contractExample("dj-repair.json"))
        _ = try JSONDecoder().decode(DjTransitionResponse.self, from: contractExample("dj-transition.json"))
    }

    func testTheSessionExampleDecodes() throws {
        let session = try JSONDecoder().decode(SessionResponse.self, from: contractExample("session.json"))
        XCTAssertEqual(session.contract.verdict, .ok)
        XCTAssertEqual(session.account?.displayName, "Ana")
        XCTAssertTrue(session.capabilities.contains(.radio))
    }

    func testThePageExampleDecodes() throws {
        let page = try JSONDecoder().decode(Page.self, from: contractExample("pages-album.json"))
        XCTAssertEqual(page.kind, .catalogAlbum)
        XCTAssertEqual(page.sections.map(\.layout), [.rows, .rail])
        XCTAssertEqual(page.sections[0].cards[0].playable?.duration, 223)
        XCTAssertEqual(page.sections[1].title?.params["artist"], "Queen")
        XCTAssertEqual(page.sections[1].cards[0].actions, [.open, .save, .download])
    }

    func testThePlanCommandExampleDecodes() throws {
        let result = try JSONDecoder().decode(CommandResult.self, from: contractExample("commands-plan.json"))
        XCTAssertEqual(result.verb, .plan)
        XCTAssertEqual(result.status, .done)
        XCTAssertNil(result.item)
        XCTAssertEqual(result.plan?.items[0].playable?.ref, "item:4f0c1a2b")
        XCTAssertEqual(result.plan?.items[0].playable?.media, "/api/v1/media/item:4f0c1a2b")
        XCTAssertEqual(result.plan?.items[1].playable?.duration, 240)
    }

    func testTheSyncExampleDecodes() throws {
        let document = try JSONDecoder().decode(SyncDocument.self, from: contractExample("sync.json"))
        XCTAssertEqual(document.items.map(\.ref), ["item:5d41402a-bc4b-2a76-b971-9d911017c592", "item:9f86d081884c7d65"])
        XCTAssertEqual(document.items[0].source, .preview)
        XCTAssertEqual(document.files[0].audioQuality, .lossy)
        XCTAssertEqual(document.playlists[0].items.count, 2)
        XCTAssertEqual(document.savedEntities[0].kind, .artist)
        XCTAssertEqual(document.settings["playlist_order"], .array([.string("Road")]))
    }

    func testAnEnumValueThisBuildDoesNotKnowDecodesAsUnknown() throws {
        let decoded = try JSONDecoder().decode([ListeningPlanIntent].self, from: Data(#"["radio","jam"]"#.utf8))
        XCTAssertEqual(decoded, [.radio, .unknown("jam")])
        XCTAssertEqual(decoded.map(\.rawValue), ["radio", "jam"])
    }

    func testAnEnumEncodesItsWireValue() throws {
        let encoded = try JSONEncoder().encode([ListeningPlanIntent.autoMode])
        XCTAssertEqual(String(decoding: encoded, as: UTF8.self), #"["auto_mode"]"#)
    }

    func testJSONValueRoundTrips() throws {
        let text = #"{"a":[1,"b",true,null]}"#
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        XCTAssertEqual(value, .object(["a": .array([.number(1), .string("b"), .bool(true), .null])]))
        let again = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(again, value)
    }
}
