import Foundation
import OSLog
import SoundsibleCore

/// The app's loggers, all under one subsystem so a single filter shows them.
///
/// Read them from Linux with `scripts/ios_device.sh logs`, which keeps only
/// this subsystem out of the thousands of lines a second iOS writes.
///
/// iOS hides every interpolated value as `<private>` unless the call says
/// otherwise, which leaves a log that says *that* something failed but never
/// *what*. Values that are not secrets — paths, status codes, track IDs, error
/// descriptions — are therefore logged with `privacy: .public`. Tokens, pairing
/// codes and full request headers are never logged at all.
///
/// `nonisolated`: the target defaults to `MainActor`, and these are used from
/// network and audio callbacks that run elsewhere. `Logger` is `Sendable`.
nonisolated enum Log {
    static let subsystem = "com.soundsible.player"

    static let network = Logger(subsystem: subsystem, category: "network")
    static let lifecycle = Logger(subsystem: subsystem, category: "lifecycle")
}

/// Logs every request the client sends: method, path, status, size and time.
///
/// Wraps the real transport so the kit, which has no `os` on Linux, stays
/// unaware of it. The query string is left out because it is where a URL would
/// carry anything sensitive; the engine's API keeps credentials in headers.
nonisolated struct LoggingTransport: HTTPTransport {
    let base: any HTTPTransport

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let method = request.httpMethod ?? "GET"
        let path = request.url?.path ?? "?"
        let started = ContinuousClock.now
        do {
            let (data, response) = try await base.send(request)
            let elapsed = started.duration(to: .now)
            let level: OSLogType = response.statusCode >= 400 ? .error : .info
            Log.network.log(
                level: level,
                "\(method, privacy: .public) \(path, privacy: .public) -> \(response.statusCode, privacy: .public) \(data.count, privacy: .public) B in \(elapsed.formatted(.units(allowed: [.milliseconds])), privacy: .public)"
            )
            return (data, response)
        } catch {
            Log.network.error(
                "\(method, privacy: .public) \(path, privacy: .public) failed: \(error.localizedDescription, privacy: .public)"
            )
            throw error
        }
    }
}
