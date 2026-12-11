import XCTest
@testable import SoundsibleCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class ReleaseInfoTests: XCTestCase {
    func testALaterReleaseIsNewer() {
        let release = ReleaseInfo(latest: "0.44.0", notesURL: nil)
        XCTAssertTrue(release.isNewer(than: "0.43.0"))
        XCTAssertTrue(ReleaseInfo(latest: "0.43.10", notesURL: nil).isNewer(than: "0.43.9"))
        XCTAssertFalse(release.isNewer(than: "0.44.0"))
        XCTAssertFalse(release.isNewer(than: "1.0.0"))
    }

    func testOnlyReleasesAreCompared() {
        XCTAssertFalse(ReleaseInfo(latest: "0.44.0-rc.1", notesURL: nil).isNewer(than: "0.43.0"))
        XCTAssertFalse(ReleaseInfo(latest: "0.44.0", notesURL: nil).isNewer(than: "edge"))
        XCTAssertFalse(ReleaseInfo(latest: nil, notesURL: nil).isNewer(than: "0.43.0"))
    }

    func testTheClientAsksTheEngineAndDecodesItsAnswer() async throws {
        let transport = StubTransport(json: """
        {"current":"0.44.0","latest":"0.44.0","notes_url":"https://example.invalid/v0.44.0",
         "available":false,"can_apply":false,"reason":null,"error":null}
        """)
        let client = SoundsibleClient(
            transport: transport,
            tokenStore: InMemoryTokenStore(
                connection: ServerConnection(baseURL: URL(string: "http://soundsible.local:5005")!, token: "tok")
            )
        )

        let release = try await client.latestRelease()

        XCTAssertEqual(release, ReleaseInfo(latest: "0.44.0", notesURL: "https://example.invalid/v0.44.0"))
        XCTAssertEqual(transport.requests.first?.url?.path, "/api/updates")
    }
}
