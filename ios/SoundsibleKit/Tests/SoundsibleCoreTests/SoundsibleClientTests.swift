import XCTest
import SoundsibleContract
@testable import SoundsibleCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Answers canned responses and records what was asked.
final class StubTransport: HTTPTransport, @unchecked Sendable {
    struct Exchange {
        let status: Int
        let body: Data
    }

    private let lock = NSLock()
    private var queued: [Exchange]
    private(set) var requests: [URLRequest] = []

    init(_ queued: [Exchange]) {
        self.queued = queued
    }

    convenience init(status: Int = 200, json: String) {
        self.init([Exchange(status: status, body: Data(json.utf8))])
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        // `withLock` rather than `lock()`/`unlock()`: Swift 6 rejects the pair
        // in an async context, because nothing stops a suspension between them
        // from parking the task while it still holds the lock.
        let exchange = lock.withLock {
            requests.append(request)
            return queued.isEmpty ? Exchange(status: 500, body: Data()) : queued.removeFirst()
        }

        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: exchange.status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (exchange.body, response)
    }
}

private func makeStore(
    base: String = "http://soundsible.local:5005",
    token: String = "tok"
) -> InMemoryTokenStore {
    InMemoryTokenStore(
        connection: ServerConnection(baseURL: URL(string: base)!, token: token)
    )
}

final class SoundsibleClientTests: XCTestCase {
    func testHandshakeDeclaresTheContractAndIntersectsCapabilities() async throws {
        let transport = StubTransport(json: """
        {"engine_version":"test","contract":{"current":1,"served":[0,1],"client":1,"verdict":"ok"},
         "requires_login":true,"account":null,"products":[],"capabilities":["search","podcasts","future"]}
        """)
        let client = SoundsibleClient(transport: transport, tokenStore: makeStore())

        let session = try await client.stationSession()

        XCTAssertEqual(session.capabilities(implemented: [.search, .radio]), [.search])
        XCTAssertEqual(transport.requests[0].url?.path, "/api/session")
        XCTAssertEqual(transport.requests[0].value(forHTTPHeaderField: "X-Soundsible-Contract"), "1")
    }

    func testHandshakeRecognizesAnAppOutsideTheCompatibilityWindow() async throws {
        let transport = StubTransport(json: """
        {"engine_version":"test","contract":{"current":3,"served":[2,3],"client":1,"verdict":"update_app"},
         "requires_login":true,"account":null,"products":[],"capabilities":[]}
        """)
        let client = SoundsibleClient(transport: transport, tokenStore: makeStore())

        let session = try await client.stationSession()

        XCTAssertEqual(session, .updateApp)
    }

    func testMissingHandshakeRequiresAnEngineUpdate() async throws {
        let client = SoundsibleClient(
            transport: StubTransport(status: 404, json: "{}"),
            tokenStore: makeStore()
        )

        let session = try await client.stationSession()

        XCTAssertEqual(session, .updateEngine)
    }

    // MARK: - Failures

    func testUnauthorizedIsDistinctFromOtherFailures() async {
        let transport = StubTransport(status: 401, json: #"{"error":"Authentication required"}"#)
        let client = SoundsibleClient(transport: transport, tokenStore: makeStore())

        do {
            _ = try await client.homePage()
            XCTFail("A 401 must not look like success")
        } catch {
            XCTAssertEqual(error as? SoundsibleError, .unauthorized)
        }
    }

    func testServerErrorMessageIsSurfaced() async {
        let transport = StubTransport(status: 404, json: #"{"error":"Playlist not found"}"#)
        let client = SoundsibleClient(transport: transport, tokenStore: makeStore())

        do {
            _ = try await client.page(ref: "playlist:missing")
            XCTFail("A 404 must not look like success")
        } catch {
            XCTAssertEqual(
                error as? SoundsibleError,
                .http(status: 404, message: "Playlist not found")
            )
        }
    }

    func testWithoutAPairedServerNothingIsSent() async {
        let transport = StubTransport(json: "{}")
        let client = SoundsibleClient(transport: transport, tokenStore: InMemoryTokenStore())

        do {
            _ = try await client.homePage()
            XCTFail("An unpaired app must not reach the network")
        } catch {
            XCTAssertEqual(error as? SoundsibleError, .notConfigured)
            XCTAssertTrue(transport.requests.isEmpty)
        }
    }

    // MARK: - Writes

    func testExplicitCommandContextRejectsAnOldPairing() async throws {
        let transport = StubTransport(json: #"{"verb":"save","ref":"item:song","status":"done"}"#)
        let store = makeStore()
        let current = try XCTUnwrap(store.load())
        let old = ServerConnection(baseURL: current.baseURL, token: "former-token")
        let client = SoundsibleClient(transport: transport, tokenStore: store)
        let request = CommandRequest(ref: "item:song")

        do {
            _ = try await client.sendCommand(.save, request, using: old)
            XCTFail("Expected stale pairing to be rejected")
        } catch is CancellationError {
            XCTAssertTrue(transport.requests.isEmpty)
        }

        let result = try await client.sendCommand(.save, request, using: current)
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(transport.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
    }

    func testDeviceRegistrationAnnouncesItselfAsIOS() async throws {
        let transport = StubTransport(json: "{}")
        let client = SoundsibleClient(transport: transport, tokenStore: makeStore())

        try await client.registerDevice(
            DeviceRegistration(deviceID: "abc", deviceName: "iPhone")
        )

        let request = transport.requests[0]
        XCTAssertEqual(request.httpMethod, "POST")
        let body = try XCTUnwrap(request.httpBody)
        let decoded = try JSONDecoder().decode(DeviceRegistration.self, from: body)
        XCTAssertEqual(decoded.deviceType, "ios")
        XCTAssertEqual(decoded.deviceID, "abc")
    }

    func testPlaybackStateIsPublishedAsAPut() async throws {
        let transport = StubTransport(json: "{}")
        let client = SoundsibleClient(transport: transport, tokenStore: makeStore())

        try await client.publishPlaybackState(
            RemotePlaybackState(trackID: "t1", positionSec: 12.5, isPlaying: true, deviceID: "abc")
        )

        let request = transport.requests[0]
        XCTAssertEqual(request.httpMethod, "PUT")
        XCTAssertEqual(request.url?.path, "/api/playback/state")
        let json = try JSONSerialization.jsonObject(
            with: try XCTUnwrap(request.httpBody)
        ) as? [String: Any]
        XCTAssertEqual(json?["track_id"] as? String, "t1")
        XCTAssertEqual(json?["position_sec"] as? Double, 12.5)
    }
}

final class ServerConnectionTests: XCTestCase {
    func testRelativePathsResolveAgainstTheServerRoot() {
        let connection = ServerConnection(
            baseURL: URL(string: "http://100.64.0.1:5005")!,
            token: "t"
        )

        XCTAssertEqual(
            connection.resolve("/api/static/stream/t1")?.absoluteString,
            "http://100.64.0.1:5005/api/static/stream/t1"
        )
    }

    func testAbsoluteURLsArePassedThrough() {
        let connection = ServerConnection(
            baseURL: URL(string: "http://100.64.0.1:5005")!,
            token: "t"
        )

        XCTAssertEqual(
            connection.resolve("https://cdn.example.com/cover.jpg")?.absoluteString,
            "https://cdn.example.com/cover.jpg"
        )
    }

    func testBaseURLWithASubPathIsPreserved() {
        let connection = ServerConnection(
            baseURL: URL(string: "https://home.example.ts.net/soundsible/")!,
            token: "t"
        )

        XCTAssertEqual(
            connection.resolve("api/car/home")?.absoluteString,
            "https://home.example.ts.net/soundsible/api/car/home"
        )
    }
}
