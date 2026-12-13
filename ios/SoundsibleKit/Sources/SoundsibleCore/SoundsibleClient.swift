import Foundation
import SoundsibleContract

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Everything the phone asks of a Soundsible engine.
///
/// The client is deliberately thin: the engine already ranks, plans and resolves,
/// so this type carries requests and decodes answers and holds no opinion about
/// what the library means.
public actor SoundsibleClient {
    private let transport: HTTPTransport
    private let tokenStore: TokenStore
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder
    private var mediaCredential: (station: ServerConnection, id: UUID, task: Task<MediaAccess, Error>)?
    private var lyricsWrite: (id: UUID, task: Task<Int?, Error>)?

    public init(transport: HTTPTransport, tokenStore: TokenStore) {
        self.transport = transport
        self.tokenStore = tokenStore
        self.decoder = JSONDecoder()
        self.encoder = JSONEncoder()
    }

    public var connection: ServerConnection? {
        tokenStore.load()
    }

    public static let contractMajor = 1

    public func stationSession() async throws -> StationSession {
        let session: SessionResponse
        do {
            session = try await get("/api/session")
        } catch SoundsibleError.http(status: 404, message: _) {
            return .updateEngine
        }
        switch session.contract.verdict {
        case .ok where session.contract.served.contains(Self.contractMajor):
            return .compatible(session)
        case .updateApp:
            return .updateApp
        case .updateEngine:
            return .updateEngine
        default:
            throw SoundsibleError.decoding("Unrecognized contract compatibility response.")
        }
    }

    public func mediaAccess() async throws -> MediaAccess {
        guard let connection else { throw SoundsibleError.notConfigured }
        if let credential = mediaCredential, credential.station == connection {
            return try await credential.task.value
        }
        let task = Task {
            let (data, _) = try await perform("POST", "/api/v1/session/media-key", body: nil, using: connection)
            let response = try decode(MediaKeyResponse.self, from: data)
            return MediaAccess(baseURL: connection.baseURL, key: response.key)
        }
        let id = UUID()
        mediaCredential = (connection, id, task)
        do {
            return try await task.value
        } catch {
            if mediaCredential?.id == id { mediaCredential = nil }
            throw error
        }
    }

    public func forgetMediaAccess(using station: ServerConnection) {
        if mediaCredential?.station == station { mediaCredential = nil }
    }

    public func homePage() async throws -> Page {
        try await get("/api/v1/pages/home")
    }

    public func discoverPage(refresh: Bool = false, using station: ServerConnection? = nil) async throws -> Page {
        try await discoveryPage(path: "/api/v1/pages/discover", refresh: refresh, using: station)
    }

    public func newReleasesPage(refresh: Bool = false, using station: ServerConnection? = nil) async throws -> Page {
        try await discoveryPage(path: "/api/v1/pages/new_releases", refresh: refresh, using: station)
    }

    private func discoveryPage(path: String, refresh: Bool, using station: ServerConnection?) async throws -> Page {
        try Task.checkCancellation()
        if let station, station != connection { throw CancellationError() }
        let target = refresh ? "\(path)?refresh=1" : path
        let (data, _) = try await perform("GET", target, body: nil, using: station)
        try Task.checkCancellation()
        return try decode(Page.self, from: data)
    }

    public func syncCollection(cursor: String?, using station: ServerConnection) async throws -> SyncDocument? {
        var target = URLComponents()
        target.path = "/api/v1/sync"
        target.queryItems = cursor.map { [URLQueryItem(name: "cursor", value: $0)] }
        guard let path = target.string else { throw SoundsibleError.transport("Could not build the sync URL.") }
        let (data, response) = try await perform("GET", path, body: nil, using: station, acceptsNotModified: true)
        if response.statusCode == 304 { return nil }
        return try decode(SyncDocument.self, from: data)
    }

    public func recentPlayback(using station: ServerConnection) async throws -> RemotePlaybackState? {
        let (data, response) = try await perform("GET", "/api/playback/state", body: nil, using: station)
        if response.statusCode == 204 { return nil }
        return try decode(RemotePlaybackState.self, from: data)
    }

    public func searchPage(_ query: String, mode: SearchMode = .music) async throws -> Page {
        var parameters = [URLQueryItem(name: "q", value: query)]
        if mode != .music { parameters.append(URLQueryItem(name: "mode", value: mode.rawValue)) }
        return try await page(path: "/api/v1/pages/search", query: parameters)
    }

    public func podcastsPage(
        query: String = "",
        country: String? = nil,
        genre: String? = nil,
        using station: ServerConnection? = nil
    ) async throws -> Page {
        try Task.checkCancellation()
        if let station, station != connection { throw CancellationError() }
        var params: [URLQueryItem] = []
        if !query.isEmpty { params.append(URLQueryItem(name: "q", value: query)) }
        if let country { params.append(URLQueryItem(name: "country", value: country)) }
        if let genre { params.append(URLQueryItem(name: "genre", value: genre)) }
        return try await page(path: "/api/v1/pages/podcasts", query: params, using: station)
    }

    public func pairedDevices(using station: ServerConnection) async throws -> [PairedDeviceSummary] {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let (data, _) = try await perform("GET", "/api/v1/session/paired-devices", body: nil, using: station)
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        return try decode(PairedDevicesResponse.self, from: data).devices
    }

    public func revokePairedDevice(_ ref: Ref, using station: ServerConnection) async throws -> Bool {
        let result: CommandResult
        do {
            result = try await sendCommand(.revokePairedDevice, CommandRequest(ref: ref), using: station)
        } catch SoundsibleError.http(status: 404, message: _) {
            // A device can disappear between displaying the list and confirming.
            try Task.checkCancellation()
            guard station == connection else { throw CancellationError() }
            return false
        }
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        guard result.verb == .revokePairedDevice, result.ref == ref,
              result.status == .done || result.status == .unchanged else {
            throw SoundsibleError.transport("The station did not revoke the paired device.")
        }
        return true
    }

    public func podcastCountrySettings(using station: ServerConnection) async throws -> PodcastCountrySettingsResponse {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let (data, _) = try await perform("GET", "/api/v1/session/podcast-country", body: nil, using: station)
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let settings = try decode(PodcastCountrySettingsResponse.self, from: data)
        guard settings.countries.contains(settings.country) else {
            throw SoundsibleError.transport("The station sent an unsupported podcast country.")
        }
        return settings
    }

    public func setPodcastCountry(_ country: String, using station: ServerConnection) async throws {
        let ref: Ref = "station:podcasts"
        let result = try await sendCommand(.setPodcastCountry, CommandRequest(ref: ref, country: country), using: station)
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        guard result.verb == .setPodcastCountry, result.ref == ref,
              result.status == .done || result.status == .unchanged else {
            throw SoundsibleError.transport("The station did not save the podcast country.")
        }
    }

    public func page(ref: Ref, cursor: String? = nil, refresh: Bool = false) async throws -> Page {
        guard let encoded = ref.addingPercentEncoding(withAllowedCharacters: .soundsibleRefSegment) else {
            throw SoundsibleError.transport("Could not encode the content reference.")
        }
        var query: [URLQueryItem] = []
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        if refresh { query.append(URLQueryItem(name: "refresh", value: "1")) }
        return try await page(path: "/api/v1/pages/\(encoded)", query: query)
    }

    public func stationDownloadQueue(using station: ServerConnection) async throws -> DownloadQueueResponse {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let (data, _) = try await perform("GET", "/api/v1/downloads/queue", body: nil, using: station)
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        return try decode(DownloadQueueResponse.self, from: data)
    }

    public func downloaderPreferences(using station: ServerConnection) async throws -> DownloaderPreferences {
        try await requestDownloaderPreferences("GET", update: nil, using: station)
    }

    public func updateDownloaderPreferences(
        _ update: DownloaderPreferencesUpdate, using station: ServerConnection
    ) async throws -> DownloaderPreferences {
        try await requestDownloaderPreferences("POST", update: update, using: station)
    }

    private func requestDownloaderPreferences(
        _ method: String, update: DownloaderPreferencesUpdate?, using station: ServerConnection
    ) async throws -> DownloaderPreferences {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let body = try update.map { try encoder.encode($0) }
        let (data, _) = try await perform(method, "/api/v1/downloads/preferences", body: body, using: station)
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        return try decode(DownloaderPreferences.self, from: data)
    }

    public func lyrics(ref: String, using station: ServerConnection? = nil) async throws -> LyricsDocument {
        guard let encoded = ref.addingPercentEncoding(withAllowedCharacters: .soundsibleRefSegment) else {
            throw SoundsibleError.transport("Could not encode the content reference.")
        }
        // A reopened reader should see any save still finishing from the previous view.
        if let lyricsWrite { _ = await lyricsWrite.task.result }
        try Task.checkCancellation()
        if let station, station != connection { throw CancellationError() }
        let (data, _) = try await perform("GET", "/api/v1/lyrics/\(encoded)", body: nil, using: station)
        try Task.checkCancellation()
        if let station, station != connection { throw CancellationError() }
        return LyricsDocument(try decode(LyricsReadResponse.self, from: data))
    }

    private func page(path: String, query: [URLQueryItem], using station: ServerConnection? = nil) async throws -> Page {
        var target = URLComponents()
        target.percentEncodedPath = path
        if !query.isEmpty {
            target.queryItems = query
            // Flask parses query parameters as form data, where a bare plus is a space.
            target.percentEncodedQuery = target.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let targetPath = target.string else {
            throw SoundsibleError.transport("Could not build the page URL.")
        }
        let (data, _) = try await perform("GET", targetPath, body: nil, using: station)
        try Task.checkCancellation()
        return try decode(Page.self, from: data)
    }

    public func autoplayDefault(using station: ServerConnection) async throws -> Bool {
        struct DiscoverySettings: Decodable {
            let autoplayEnabled: Bool

            enum CodingKeys: String, CodingKey {
                case autoplayEnabled = "autoplay_enabled"
            }
        }
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let (data, _) = try await perform("GET", "/api/discovery/settings", body: nil, using: station)
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        return try decode(DiscoverySettings.self, from: data).autoplayEnabled
    }

    public func setAutoplayDefault(_ enabled: Bool, using station: ServerConnection) async throws {
        let ref: Ref = "station:playback"
        let result = try await sendCommand(.setAutoplayDefault, CommandRequest(ref: ref, enabled: enabled), using: station)
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        guard result.verb == .setAutoplayDefault, result.ref == ref,
              result.status == .done || result.status == .unchanged else {
            throw SoundsibleError.transport("The station did not save the Autoplay default.")
        }
    }

    public func discoverySettings(using station: ServerConnection) async throws -> DiscoverySettingsResponse {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let (data, _) = try await perform("GET", "/api/v1/session/discovery-settings", body: nil, using: station)
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        return try decode(DiscoverySettingsResponse.self, from: data)
    }

    public func recordListeningEvent(
        _ request: ListeningEventRequest, using station: ServerConnection
    ) async throws -> ListeningEventReceipt {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let (data, _) = try await perform(
            "POST", "/api/v1/session/listening-events", body: try encoder.encode(request),
            using: station, timeout: 10
        )
        return try decode(ListeningEventReceipt.self, from: data)
    }

    public func updateDiscoveryLearning(
        _ enabled: Bool?, idempotencyKey: UUID, using station: ServerConnection
    ) async throws {
        let verb: CommandVerb = enabled == nil ? .resetDiscoveryProfile : .setDiscoveryLearning
        let ref: Ref = "station:discover"
        let result = try await sendCommand(
            verb, CommandRequest(ref: ref, enabled: enabled), idempotencyKey: idempotencyKey, using: station
        )
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        guard result.verb == verb, result.ref == ref,
              result.status == .done || result.status == .unchanged else {
            throw SoundsibleError.transport("The station did not update recommendation learning.")
        }
    }

    public func sendCommand(
        _ verb: CommandVerb,
        _ body: CommandRequest,
        idempotencyKey: UUID = UUID(),
        using station: ServerConnection? = nil
    ) async throws -> CommandResult {
        try Task.checkCancellation()
        if let station, station != connection { throw CancellationError() }
        if case .unknown = verb {
            throw SoundsibleError.transport("This command is unavailable in this app.")
        }
        let (data, _) = try await perform(
            "POST",
            "/api/v1/commands/\(verb.rawValue)",
            body: try encoder.encode(body),
            idempotencyKey: idempotencyKey,
            using: station
        )
        return try decode(CommandResult.self, from: data)
    }

    // MARK: - Presence and playback state

    @discardableResult
    public func registerDevice(_ registration: DeviceRegistration) async throws -> Bool {
        _ = try await send(
            "POST",
            "/api/devices/register",
            body: try encoder.encode(registration)
        )
        return true
    }

    @discardableResult
    public func publishPlaybackState(_ state: RemotePlaybackState, using station: ServerConnection? = nil) async throws -> PlaybackStateReceipt {
        let (data, _) = try await perform("PUT", "/api/playback/state", body: try encoder.encode(state), using: station)
        return try decode(PlaybackStateReceipt.self, from: data)
    }

    /// Confirm the stored credential is still good.
    ///
    /// Used on launch: a revoked device should say so plainly instead of failing
    /// one screen at a time.
    public func verifyPairing() async throws -> Bool {
        let (_, response) = try await perform("GET", "/api/pairing/verify", body: nil)
        return response.statusCode == 200
    }

    // MARK: - Updates

    /// The newest release the engine knows of.
    public func latestRelease() async throws -> ReleaseInfo {
        try await get("/api/updates")
    }

    // MARK: - Pairing

    /// Claim a visible pairing code.
    ///
    /// When the owner has the QR sheet open with auto-confirm on, the engine
    /// answers 201 with the token and pairing is done. Otherwise it answers 200
    /// and the session waits for the owner — a state this app cannot resolve,
    /// because the plaintext token is handed to whoever confirms and is never
    /// stored. `PairingCoordinator` turns that into an explicit instruction
    /// rather than a spinner that never ends.
    public func claimPairingCode(
        baseURL: URL,
        code: String,
        deviceName: String
    ) async throws -> PairingClaim {
        struct ClaimBody: Encodable {
            let code: String
            let device_name: String
            let device_type: String
            let app_access: Bool
        }
        let body = try encoder.encode(
            ClaimBody(
                code: code.uppercased(),
                device_name: deviceName,
                device_type: "ios",
                app_access: true
            )
        )
        var request = URLRequest(
            url: URL(string: "/api/pairing/sessions/claim", relativeTo: baseURL)!.absoluteURL
        )
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let (data, response) = try await transport.send(request)
        try Self.throwIfFailed(data: data, response: response, decoder: decoder)

        struct ClaimResponse: Decodable {
            let token: String?
            let id: String?
            let status: String?
        }
        let decoded = try decode(ClaimResponse.self, from: data)
        return PairingClaim(sessionID: decoded.id, status: decoded.status, token: decoded.token)
    }

    // MARK: - Plumbing

    private func get<T: Decodable>(_ path: String) async throws -> T {
        let (data, _) = try await perform("GET", path, body: nil)
        return try decode(T.self, from: data)
    }

    @discardableResult
    private func send(_ method: String, _ path: String, body: Data?) async throws -> Data {
        let (data, _) = try await perform(method, path, body: body)
        return data
    }

    private func perform(
        _ method: String,
        _ path: String,
        body: Data?,
        contentType: String = "application/json",
        idempotencyKey: UUID? = nil,
        using station: ServerConnection? = nil,
        acceptsNotModified: Bool = false,
        acceptsCommandFailure: Bool = false,
        timeout: TimeInterval? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        guard let connection = station ?? tokenStore.load() else {
            throw SoundsibleError.notConfigured
        }
        guard let url = connection.resolve(path) else {
            throw SoundsibleError.transport("Could not build a URL for \(path)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let timeout { request.timeoutInterval = timeout }
        request.httpBody = body
        if body != nil {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        request.setValue("Bearer \(connection.token)", forHTTPHeaderField: "Authorization")
        request.setValue(String(Self.contractMajor), forHTTPHeaderField: "X-Soundsible-Contract")
        if let idempotencyKey {
            request.setValue(idempotencyKey.uuidString, forHTTPHeaderField: "Idempotency-Key")
        }

        let (data, response) = try await transport.send(request)
        if acceptsNotModified, response.statusCode == 304 { return (data, response) }
        if acceptsCommandFailure, [400, 404, 409, 503, 504].contains(response.statusCode) { return (data, response) }
        try Self.throwIfFailed(data: data, response: response, decoder: decoder)
        return (data, response)
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw SoundsibleError.decoding(String(describing: error))
        }
    }

    static func throwIfFailed(
        data: Data,
        response: HTTPURLResponse,
        decoder: JSONDecoder
    ) throws {
        guard !(200..<300).contains(response.statusCode) else { return }
        if response.statusCode == 401 || response.statusCode == 403 {
            throw SoundsibleError.unauthorized
        }
        let message = (try? decoder.decode(ErrorBody.self, from: data))?.error ?? ""
        throw SoundsibleError.http(status: response.statusCode, message: message)
    }
}

extension CharacterSet {
    static let soundsibleRefSegment = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:"
    )
}

extension SoundsibleClient {
    public func setLyricsOffset(_ offsetMs: Int?, ref: Ref, using station: ServerConnection) async throws -> Int? {
        guard let encoded = ref.addingPercentEncoding(withAllowedCharacters: .soundsibleRefSegment) else {
            throw SoundsibleError.transport("Could not encode the content reference.")
        }
        let previous = lyricsWrite?.task
        let id = UUID()
        let task = Task {
            if let previous { _ = await previous.result }
            guard station == connection else { throw CancellationError() }
            let body = try encoder.encode(["offset_ms": offsetMs])
            let (data, _) = try await perform("PUT", "/api/v1/lyrics/\(encoded)/offset", body: body, using: station)
            return try decode(LyricsOffset.self, from: data).offsetMs
        }
        lyricsWrite = (id, task)
        defer { if lyricsWrite?.id == id { lyricsWrite = nil } }
        return try await task.value
    }
}

extension SoundsibleClient {
    public func editTrackMetadata(
        _ title: String, artist: String, album: String, albumArtist: String?,
        ref: Ref, using station: ServerConnection
    ) async throws {
        let body = try encoder.encode(["title": title, "artist": artist, "album": album, "album_artist": albumArtist])
        try await writeTrackMetadata("metadata", ref: ref, body: body, using: station)
    }

    public func uploadTrackArtwork(_ image: Data, ref: Ref, using station: ServerConnection) async throws {
        let boundary = UUID().uuidString
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"cover.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
        body.append(image)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        try await writeTrackMetadata("cover", ref: ref, body: body,
                                     contentType: "multipart/form-data; boundary=\(boundary)", using: station)
    }

    public func removeTrackArtwork(ref: Ref, using station: ServerConnection) async throws {
        try await writeTrackMetadata("cover/none", ref: ref, body: nil, using: station)
    }

    private func writeTrackMetadata(
        _ operation: String, ref: Ref, body: Data?, contentType: String = "application/json",
        using station: ServerConnection
    ) async throws {
        guard ref.hasPrefix("file:"), let encoded = ref.addingPercentEncoding(withAllowedCharacters: .soundsibleRefSegment),
              station == connection else { throw CancellationError() }
        let (data, _) = try await perform(
            "POST", "/api/v1/library/files/\(encoded)/\(operation)", body: body, contentType: contentType, using: station
        )
        let result = try decode(TrackMetadataResult.self, from: data)
        guard result.status == "success", result.ref == ref else {
            throw SoundsibleError.decoding("The station did not confirm the file change.")
        }
    }
}

extension SoundsibleClient {
    public func playbackDevices(using station: ServerConnection) async throws -> [PlaybackDevice] {
        try Task.checkCancellation()
        guard connection == station else { throw CancellationError() }
        let (data, _) = try await perform("GET", "/api/devices", body: nil, using: station)
        return try decode(PlaybackDeviceList.self, from: data).devices
    }

    public func playOnDevice(
        _ deviceID: String, track: RemotePlaybackTrack, using station: ServerConnection
    ) async throws -> RemotePlaybackAnswer {
        try Task.checkCancellation()
        guard connection == station else { throw CancellationError() }
        guard !deviceID.isEmpty,
              let segment = deviceID.addingPercentEncoding(withAllowedCharacters: .soundsibleRefSegment) else {
            throw SoundsibleError.transport("Could not encode the playback device ID.")
        }
        let body = try encoder.encode(RemotePlayRequest(track: track))
        let (data, response) = try await perform(
            "POST", "/api/devices/\(segment)/commands", body: body, using: station,
            acceptsCommandFailure: true, timeout: 10
        )
        let answer = try decode(RemotePlaybackAnswer.self, from: data)
        guard (200..<300).contains(response.statusCode) == (answer.status == .applied) else {
            throw SoundsibleError.decoding("Playback command status did not match its HTTP response.")
        }
        return answer
    }
}
