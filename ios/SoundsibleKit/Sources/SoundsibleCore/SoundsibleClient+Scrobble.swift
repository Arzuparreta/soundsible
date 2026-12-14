import Foundation
import SoundsibleContract

extension SoundsibleClient {
    public func scrobbleStatus(using station: ServerConnection) async throws -> ScrobbleStatusResponse {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        return try await get("/api/scrobble", using: station)
    }

    public func connectListenBrainz(
        token: String,
        server: String? = nil,
        using station: ServerConnection
    ) async throws {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        struct ConnectBody: Encodable {
            let token: String
            let server: String?
        }
        let body = try encoder.encode(ConnectBody(token: token, server: server))
        _ = try await perform("PUT", "/api/scrobble/listenbrainz", body: body, using: station)
    }

    public func connectMaloja(
        server: String,
        token: String,
        using station: ServerConnection
    ) async throws {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        struct ConnectBody: Encodable {
            let server: String
            let token: String
        }
        let body = try encoder.encode(ConnectBody(server: server, token: token))
        _ = try await perform("PUT", "/api/scrobble/maloja", body: body, using: station)
    }

    public func authorizeLastFm(using station: ServerConnection) async throws -> URL {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let (data, _) = try await perform("POST", "/api/scrobble/lastfm/authorize", body: Data("{}".utf8), using: station)
        let response = try decode(ScrobbleAuthorizeResponse.self, from: data)
        guard let url = URL(string: response.url) else {
            throw SoundsibleError.decoding("Invalid Last.fm authorization URL.")
        }
        return url
    }

    public func completeLastFm(using station: ServerConnection) async throws {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        _ = try await perform("POST", "/api/scrobble/lastfm/complete", body: Data("{}".utf8), using: station)
    }

    public func configureLastFmApp(
        apiKey: String,
        apiSecret: String,
        using station: ServerConnection
    ) async throws {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        struct AppBody: Encodable {
            let api_key: String
            let api_secret: String
        }
        let body = try encoder.encode(AppBody(api_key: apiKey, api_secret: apiSecret))
        _ = try await perform("PUT", "/api/scrobble/lastfm/app", body: body, using: station)
    }

    public func clearLastFmApp(using station: ServerConnection) async throws {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        _ = try await perform("DELETE", "/api/scrobble/lastfm/app", body: nil, using: station)
    }

    public func setScrobbleEnabled(
        _ service: ScrobbleServiceId,
        enabled: Bool,
        using station: ServerConnection
    ) async throws {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let body = try encoder.encode(["enabled": enabled])
        _ = try await perform("PATCH", "/api/scrobble/\(service.rawValue)", body: body, using: station)
    }

    public func disconnectScrobble(_ service: ScrobbleServiceId, using station: ServerConnection) async throws {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        _ = try await perform("DELETE", "/api/scrobble/\(service.rawValue)", body: nil, using: station)
    }

    public func retryScrobble(_ service: ScrobbleServiceId, using station: ServerConnection) async throws {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        _ = try await perform("POST", "/api/scrobble/\(service.rawValue)/retry", body: Data("{}".utf8), using: station)
    }
}
