import XCTest
import SoundsibleContract
@testable import SoundsibleCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Answers by path and lets a test hold a request open.
private final class RoutingTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: [(Int, String)]]
    private var held: Set<String>
    private(set) var requests: [URLRequest] = []

    init(_ answers: [String: [(Int, String)]], hold: Set<String> = []) {
        self.answers = answers
        self.held = hold
    }

    func requests(to path: String) -> [URLRequest] {
        lock.withLock { requests.filter { $0.url?.path == path } }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let path = request.url?.path ?? ""
        let (status, body, hold) = lock.withLock { () -> (Int, String, Bool) in
            requests.append(request)
            var queue = answers[path] ?? []
            let next = queue.isEmpty ? (200, "{}") : queue.removeFirst()
            answers[path] = queue
            return (next.0, next.1, held.contains(path))
        }
        if hold {
            // Park until cancelled, like a real in-flight request.
            while true { try await Task.sleep(nanoseconds: 5_000_000) }
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        return (Data(body.utf8), response)
    }
}

private func planJSON(warming: Bool, retryAfter: Double? = nil, emptyReason: String? = nil) -> String {
    var object: [String: Any] = [
        "v": 1, "plan_id": "p", "intent": "auto_mode", "profile": "auto", "seed_identity": "s",
        "items": [], "degraded": false, "pool_counts": ["local": 0, "related": 0, "discovery": 0], "generated_at": 0,
        "source_profile": "auto", "seed_analysis": [:], "analysis_coverage": ["candidates": 0, "analysed": 0, "cohort": 0, "cohort_analysed": 0, "bridges": 0],
    ]
    if warming { object["warming"] = true }
    if let retryAfter { object["retry_after"] = retryAfter }
    if let emptyReason { object["empty_reason"] = emptyReason }
    return String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
}

final class DjWorkClientTests: XCTestCase {
    private let station = ServerConnection(baseURL: URL(string: "http://engine.test:5005")!, token: "tok")

    private func make(_ transport: RoutingTransport, sleeps: SleepLog = SleepLog()) -> (SoundsibleClient, SleepLog) {
        let work = DjWorkClient(clientID: "ios-test", sleep: { await sleeps.record($0) })
        let client = SoundsibleClient(
            transport: transport,
            tokenStore: InMemoryTokenStore(connection: station),
            djWork: work
        )
        return (client, sleeps)
    }

    private func source() -> DjSourceInput {
        DjSourceInput(id: "s", label: "L", activation: 1, tracks: [DjSourceTrackInput(id: "t", title: "T", artist: "A")])
    }

    func testOwnerHeaderIsCompactJSONTheEngineParses() async throws {
        let transport = RoutingTransport(["/api/discovery/music/dj-plan": [(200, planJSON(warming: false))]])
        let (client, _) = make(transport)
        client.djWork.beginSession()
        client.djWork.beginSession()
        _ = try await client.djWork.plan(sources: [source()], using: station)

        let request = try XCTUnwrap(transport.requests(to: "/api/discovery/music/dj-plan").first)
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Soundsible-Work"), #"{"client":"ios-test","epoch":2}"#)
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Soundsible-Dj-Rates"), "fixed")
        let id = try XCTUnwrap(request.value(forHTTPHeaderField: "X-Soundsible-Work-Request"))
        XCTAssertNotNil(id.range(of: "^[A-Za-z0-9_.-]{1,96}$", options: .regularExpression))
    }

    /// The engine refuses an epoch lower than the last one it saw for a
    /// client name, and every process starts counting again: a name kept
    /// across launches failed the first DJ after a relaunch with 409.
    func testEveryProcessDeclaresItsOwnClient() {
        let first = DjWorkClient().scope
        let second = DjWorkClient().scope
        XCTAssertTrue(first.client.hasPrefix("ios-"))
        XCTAssertNotEqual(first.client, second.client)
        XCTAssertEqual(first.epoch, 0)
    }

    func testWorkSyncAndCloseTravelUnderTheSameOwner() async throws {
        let transport = RoutingTransport([:])
        let (client, _) = make(transport)
        client.djWork.beginSession()
        try await client.djWork.syncWork(tracks: [], revision: 1, using: station)
        await client.djWork.endSession(using: station)

        let calls = transport.requests(to: "/api/discovery/music/dj-work")
        XCTAssertEqual(calls.count, 2)
        for call in calls {
            XCTAssertEqual(call.value(forHTTPHeaderField: "X-Soundsible-Work"), #"{"client":"ios-test","epoch":1}"#)
            XCTAssertNil(call.value(forHTTPHeaderField: "X-Soundsible-Work-Request"))
        }
    }

    func testEveryPlanGetsItsOwnRequestID() async throws {
        let transport = RoutingTransport(["/api/discovery/music/dj-plan": [(200, planJSON(warming: false)), (200, planJSON(warming: false))]])
        let (client, _) = make(transport)
        client.djWork.beginSession()
        _ = try await client.djWork.plan(sources: [source()], using: station)
        _ = try await client.djWork.plan(sources: [source()], using: station)
        let ids = transport.requests(to: "/api/discovery/music/dj-plan").compactMap { $0.value(forHTTPHeaderField: "X-Soundsible-Work-Request") }
        XCTAssertEqual(Set(ids).count, 2)
    }

    func testANewerPlanCancelsTheSupersededRequestOnTheEngine() async throws {
        let transport = RoutingTransport(
            ["/api/discovery/music/dj-plan": [(200, planJSON(warming: false))]],
            hold: ["/api/discovery/music/dj-plan"]
        )
        let (client, _) = make(transport)
        client.djWork.beginSession()
        let sources = [source()]
        let station = self.station
        let first = Task { try await client.djWork.plan(sources: sources, using: station) }
        try await waitUntil { transport.requests(to: "/api/discovery/music/dj-plan").count == 1 }
        let second = Task { try await client.djWork.plan(sources: sources, using: station) }

        do {
            _ = try await first.value
            XCTFail("superseded plan must not complete")
        } catch is CancellationError {
        }
        try await waitUntil { !transport.requests(to: "/api/discovery/music/dj-work").isEmpty }
        let plans = transport.requests(to: "/api/discovery/music/dj-plan")
        let cancel = try XCTUnwrap(transport.requests(to: "/api/discovery/music/dj-work").first)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(cancel.httpBody)) as? [String: String])
        XCTAssertEqual(body["cancel_request"], plans.first?.value(forHTTPHeaderField: "X-Soundsible-Work-Request"))
        XCTAssertEqual(cancel.value(forHTTPHeaderField: "X-Soundsible-Work"), #"{"client":"ios-test","epoch":1}"#)
        second.cancel()
    }

    func testWarmingPlanIsRetriedAfterRetryAfterThenReturned() async throws {
        let transport = RoutingTransport(["/api/discovery/music/dj-plan": [
            (200, planJSON(warming: true, retryAfter: 2)),
            (200, planJSON(warming: true, retryAfter: 2)),
            (200, planJSON(warming: false)),
        ]])
        let (client, sleeps) = make(transport)
        client.djWork.beginSession()
        let response = try await client.djWork.plan(sources: [source()], using: station)
        XCTAssertNotEqual(response.warming, true)
        XCTAssertEqual(transport.requests(to: "/api/discovery/music/dj-plan").count, 3)
        let slept = await sleeps.values
        XCTAssertEqual(slept, [2, 2])
    }

    func testWarmingRetriesAreBounded() async throws {
        let warming = (200, planJSON(warming: true, retryAfter: 1))
        let transport = RoutingTransport(["/api/discovery/music/dj-plan": Array(repeating: warming, count: 10)])
        let (client, _) = make(transport)
        client.djWork.beginSession()
        let response = try await client.djWork.plan(sources: [source()], using: station)
        XCTAssertEqual(response.warming, true)
        XCTAssertEqual(
            transport.requests(to: "/api/discovery/music/dj-plan").count,
            DjWorkClient.maxWarmingRetries + 1
        )
    }

    func testTemporaryFailureEmptyPlanIsRetried() async throws {
        let transport = RoutingTransport(["/api/discovery/music/dj-plan": [
            (200, planJSON(warming: false, retryAfter: 1.5, emptyReason: "temporary_failure")),
            (200, planJSON(warming: false)),
        ]])
        let (client, sleeps) = make(transport)
        client.djWork.beginSession()
        let response = try await client.djWork.plan(sources: [source()], using: station)
        XCTAssertNil(response.emptyReason)
        XCTAssertEqual(transport.requests(to: "/api/discovery/music/dj-plan").count, 2)
        let slept = await sleeps.values
        XCTAssertEqual(slept, [1.5])
    }

    func testRecoveryFlagIsSentOnlyWhenRequested() async throws {
        let transport = RoutingTransport(["/api/discovery/music/dj-plan": [
            (200, planJSON(warming: false)),
            (200, planJSON(warming: false)),
        ]])
        let (client, _) = make(transport)
        client.djWork.beginSession()
        _ = try await client.djWork.plan(sources: [source()], using: station)
        _ = try await client.djWork.plan(sources: [source()], recovery: true, using: station)

        let requests = transport.requests(to: "/api/discovery/music/dj-plan")
        XCTAssertEqual(requests.count, 2)
        let first = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(requests[0].httpBody)) as? [String: Any])
        let second = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(requests[1].httpBody)) as? [String: Any])
        XCTAssertNil(first["recovery"])
        XCTAssertEqual(second["recovery"] as? Bool, true)
    }

    private func waitUntil(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("condition never became true")
    }
}

actor SleepLog {
    private(set) var values: [Double] = []
    func record(_ seconds: Double) { values.append(seconds) }
}
