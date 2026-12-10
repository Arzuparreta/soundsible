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
    private var mediaCredential: (ServerConnection, Task<MediaAccess, Error>)?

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
        if let (station, task) = mediaCredential, station == connection {
            return try await task.value
        }
        let task = Task {
            let (data, _) = try await perform("POST", "/api/v1/session/media-key", body: nil, using: connection)
            let response = try decode(MediaKeyResponse.self, from: data)
            return MediaAccess(baseURL: connection.baseURL, key: response.key)
        }
        mediaCredential = (connection, task)
        do {
            return try await task.value
        } catch {
            if mediaCredential?.0 == connection { mediaCredential = nil }
            throw error
        }
    }

    public func homePage() async throws -> Page {
        try await get("/api/v1/pages/home")
    }

    public func searchPage(_ query: String) async throws -> Page {
        try await page(path: "/api/v1/pages/search", query: URLQueryItem(name: "q", value: query))
    }

    public func page(ref: Ref, cursor: String? = nil) async throws -> Page {
        guard let encoded = ref.addingPercentEncoding(withAllowedCharacters: .soundsibleRefSegment) else {
            throw SoundsibleError.transport("Could not encode the content reference.")
        }
        return try await page(
            path: "/api/v1/pages/\(encoded)",
            query: cursor.map { URLQueryItem(name: "cursor", value: $0) }
        )
    }

    private func page(path: String, query: URLQueryItem?) async throws -> Page {
        var target = URLComponents()
        target.percentEncodedPath = path
        if let query {
            target.queryItems = [query]
            // Flask parses query parameters as form data, where a bare plus is a space.
            target.percentEncodedQuery = target.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let targetPath = target.string else {
            throw SoundsibleError.transport("Could not build the page URL.")
        }
        return try await get(targetPath)
    }

    public func sendCommand(
        _ verb: CommandVerb,
        _ body: CommandRequest,
        idempotencyKey: UUID = UUID()
    ) async throws -> CommandResult {
        if case .unknown = verb {
            throw SoundsibleError.transport("This command is unavailable in this app.")
        }
        let (data, _) = try await perform(
            "POST",
            "/api/v1/commands/\(verb.rawValue)",
            body: try encoder.encode(body),
            idempotencyKey: idempotencyKey
        )
        return try decode(CommandResult.self, from: data)
    }

    // MARK: - Browse

    public func home() async throws -> CarItemsResponse {
        try await get("/api/car/home")
    }

    /// Children of one browse node.
    ///
    /// The id can carry a slash (`playlist:Road Trip`), and the engine routes it
    /// through a `<path:item_id>` converter, so it is percent-encoded here
    /// against the path-allowed set rather than passed through raw.
    ///
    /// Collections are fetched page by page until every row has arrived. An
    /// unpaged answer stops at 200 rows, so "All Tracks — 391 tracks" used to
    /// list 200 of them. A node the engine does not page (`recently-played`),
    /// or an engine too old to page it, answers without `total` and the first
    /// answer is the whole node.
    public func items(_ itemID: String) async throws -> CarItemsResponse {
        let encoded = itemID.addingPercentEncoding(
            withAllowedCharacters: .soundsiblePathSegment
        ) ?? itemID
        let path = "/api/car/items/\(encoded)"
        let first: CarItemsResponse = try await get("\(path)?page=0&page_size=\(Self.pageSize)")
        guard let total = first.total else { return first }

        var items = first.items
        var page = 1
        while items.count < total {
            let next: CarItemsResponse = try await get("\(path)?page=\(page)&page_size=\(Self.pageSize)")
            // A collection that shrank while it was being read ends early
            // rather than asking for empty pages forever.
            guard !next.items.isEmpty else { break }
            items.append(contentsOf: next.items)
            page += 1
        }
        return first.replacingItems(items)
    }

    /// The engine's largest page (`MAX_CAR_ITEMS`).
    static let pageSize = 200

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
    public func publishPlaybackState(_ state: RemotePlaybackState) async throws -> Bool {
        _ = try await send("PUT", "/api/playback/state", body: try encoder.encode(state))
        return true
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
        }
        let body = try encoder.encode(
            ClaimBody(
                code: code.uppercased(),
                device_name: deviceName,
                device_type: "ios"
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
        idempotencyKey: UUID? = nil,
        using station: ServerConnection? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        guard let connection = station ?? tokenStore.load() else {
            throw SoundsibleError.notConfigured
        }
        guard let url = connection.resolve(path) else {
            throw SoundsibleError.transport("Could not build a URL for \(path)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        if body != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        request.setValue("Bearer \(connection.token)", forHTTPHeaderField: "Authorization")
        if path == "/api/session" || path.hasPrefix("/api/v1/") {
            request.setValue(String(Self.contractMajor), forHTTPHeaderField: "X-Soundsible-Contract")
        }
        if let idempotencyKey {
            request.setValue(idempotencyKey.uuidString, forHTTPHeaderField: "Idempotency-Key")
        }

        let (data, response) = try await transport.send(request)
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

    /// Path characters the engine's `<path:item_id>` converter accepts, minus the
    /// ones that would change which route matches.
    static let soundsiblePathSegment: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        set.remove(charactersIn: "?#")
        return set
    }()
}
