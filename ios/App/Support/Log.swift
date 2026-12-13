import Foundation
import OSLog
import SoundsibleCore

/// App loggers grouped under a single subsystem so `scripts/ios_device.sh logs`
/// surfaces every subsystem trace without private redaction of non-secret metadata.
nonisolated enum Log {
    static let subsystem = "com.soundsible.player"

    static let network = Logger(subsystem: subsystem, category: "network")
    static let lifecycle = Logger(subsystem: subsystem, category: "lifecycle")
    static let playback = Logger(subsystem: subsystem, category: "playback")
    static let audio = Logger(subsystem: subsystem, category: "audio")
    static let remote = Logger(subsystem: subsystem, category: "remote")
    static let socket = Logger(subsystem: subsystem, category: "socket")
    static let dj = Logger(subsystem: subsystem, category: "dj")
    static let offline = Logger(subsystem: subsystem, category: "offline")
    static let artwork = Logger(subsystem: subsystem, category: "artwork")
    static let ui = Logger(subsystem: subsystem, category: "ui")
    static let auth = Logger(subsystem: subsystem, category: "auth")
}

/// Logs every request sent through the core client without exposing query credentials or headers.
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
