import Foundation
import XCTest
@testable import SoundsibleCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A live engine to talk to. Every smoke test skips unless both variables are set.
///
///     SOUNDSIBLE_SMOKE_URL=http://127.0.0.1:5005 SOUNDSIBLE_SMOKE_TOKEN=... \
///       swift test --filter SoundsibleSmokeTests
///
/// The engine is somebody's real library: read freely, mutate only what the
/// test created itself, and put back anything it toggled.
struct SmokeEngine {
    let station: ServerConnection
    let client: SoundsibleClient

    static func connect() throws -> SmokeEngine {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["SOUNDSIBLE_SMOKE_URL"].flatMap(URL.init(string:)),
              let token = env["SOUNDSIBLE_SMOKE_TOKEN"], !token.isEmpty else {
            throw XCTSkip("Set SOUNDSIBLE_SMOKE_URL and SOUNDSIBLE_SMOKE_TOKEN to run against a live engine.")
        }
        let station = ServerConnection(baseURL: url, token: token, label: "smoke")
        let client = SoundsibleClient(
            transport: URLSessionTransport(),
            tokenStore: InMemoryTokenStore(connection: station)
        )
        return SmokeEngine(station: station, client: client)
    }
}

/// Collects the calls that failed so one run reports all of them.
final class SmokeLedger: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var passed: [String] = []
    private(set) var failed: [(String, String)] = []

    func record(_ name: String, _ body: () async throws -> Void) async {
        do {
            try await body()
            lock.withLock { passed.append(name) }
        } catch {
            lock.withLock { failed.append((name, String(describing: error))) }
        }
    }

    func assertAllPassed(file: StaticString = #filePath, line: UInt = #line) {
        for (name, reason) in failed {
            XCTFail("\(name): \(reason)", file: file, line: line)
        }
        print("smoke: \(passed.count) passed, \(failed.count) failed")
        print("smoke passed: \(passed.joined(separator: ", "))")
    }
}
