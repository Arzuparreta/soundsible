import Foundation
import SoundsibleContract

extension SoundsibleClient {
    private static let csrfHeaders = ["X-Soundsible-CSRF": "1"]

    // MARK: - Pairing sessions & TV sign-in

    public func pairingSessions(using station: ServerConnection) async throws -> [StationPairingSession] {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let (data, _) = try await perform("GET", "/api/pairing/sessions", body: nil, using: station)
        return try decode(StationPairingSessionsResponse.self, from: data).sessions
    }

    public func createPairingSession(
        expiresInSec: Int = 300,
        autoConfirm: Bool = true,
        displayActive: Bool = true,
        scopes: [String]? = nil,
        using station: ServerConnection
    ) async throws -> StationPairingSession {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        struct CreateSessionBody: Encodable {
            let expires_in_sec: Int
            let auto_confirm: Bool
            let display_active: Bool
            let scopes: [String]?
        }
        let body = try encoder.encode(
            CreateSessionBody(
                expires_in_sec: expiresInSec,
                auto_confirm: autoConfirm,
                display_active: displayActive,
                scopes: scopes
            )
        )
        let (data, _) = try await perform("POST", "/api/pairing/sessions", body: body, using: station)
        return try decode(StationPairingSession.self, from: data)
    }

    public func openPairingDisplay(
        sessionID: String,
        autoConfirm: Bool? = nil,
        using station: ServerConnection
    ) async throws -> StationPairingSession {
        struct DisplayBody: Encodable { let auto_confirm: Bool? }
        return try await pairingSessionMutation(
            sessionID: sessionID,
            action: "display-open",
            body: try encoder.encode(DisplayBody(auto_confirm: autoConfirm)),
            using: station
        )
    }

    public func closePairingDisplay(sessionID: String, using station: ServerConnection) async throws -> StationPairingSession {
        try await pairingSessionMutation(sessionID: sessionID, action: "display-close", body: nil, using: station)
    }

    public func confirmPairingSession(sessionID: String, using station: ServerConnection) async throws -> StationPairingSession {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        guard let segment = sessionID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw SoundsibleError.transport("Could not encode pairing session ID.")
        }
        struct ConfirmWrapper: Decodable { let session: StationPairingSession }
        let (data, _) = try await perform("POST", "/api/pairing/sessions/\(segment)/confirm", body: Data("{}".utf8), using: station)
        return try decode(ConfirmWrapper.self, from: data).session
    }

    public func cancelPairingSession(sessionID: String, using station: ServerConnection) async throws -> StationPairingSession {
        try await pairingSessionMutation(sessionID: sessionID, action: "cancel", body: nil, using: station)
    }

    private func pairingSessionMutation(
        sessionID: String,
        action: String,
        body: Data?,
        using station: ServerConnection
    ) async throws -> StationPairingSession {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        guard let segment = sessionID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw SoundsibleError.transport("Could not encode pairing session ID.")
        }
        let (data, _) = try await perform(
            "POST",
            "/api/pairing/sessions/\(segment)/\(action)",
            body: body ?? Data("{}".utf8),
            using: station
        )
        return try decode(StationPairingSession.self, from: data)
    }

    public func tvAuthLookup(code: String, using station: ServerConnection) async throws -> TvAuthLookupResponse {
        try await postTvAuth("lookup", code: code, as: TvAuthLookupResponse.self, using: station)
    }

    public func tvAuthApprove(code: String, using station: ServerConnection) async throws -> TvAuthDecisionResponse {
        try await postTvAuth("approve", code: code, as: TvAuthDecisionResponse.self, using: station)
    }

    public func tvAuthDeny(code: String, using station: ServerConnection) async throws -> TvAuthDecisionResponse {
        try await postTvAuth("deny", code: code, as: TvAuthDecisionResponse.self, using: station)
    }

    private func postTvAuth<T: Decodable>(
        _ action: String,
        code: String,
        as type: T.Type,
        using station: ServerConnection
    ) async throws -> T {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let body = try encoder.encode(["code": code])
        let (data, _) = try await perform(
            "POST",
            "/api/tv-auth/\(action)",
            body: body,
            extraHeaders: Self.csrfHeaders,
            using: station
        )
        return try decode(type, from: data)
    }

    // MARK: - Users and invitations

    public func stationUsers(using station: ServerConnection) async throws -> StationUsersResponse {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        return try await get("/api/users", using: station)
    }

    public func createStationUser(
        username: String,
        password: String?,
        displayName: String?,
        role: String,
        using station: ServerConnection
    ) async throws -> StationUserMutationResponse {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        struct CreateUserBody: Encodable {
            let username: String
            let password: String?
            let display_name: String?
            let role: String
        }
        let body = try encoder.encode(
            CreateUserBody(username: username, password: password, display_name: displayName, role: role)
        )
        let (data, _) = try await perform("POST", "/api/users", body: body, using: station)
        return try decode(StationUserMutationResponse.self, from: data)
    }

    public func updateStationUser(
        userID: String,
        displayName: String? = nil,
        role: String? = nil,
        disabled: Bool? = nil,
        username: String? = nil,
        using station: ServerConnection
    ) async throws -> StationUserMutationResponse {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        guard let segment = userID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw SoundsibleError.transport("Could not encode user identifier.")
        }
        struct UpdateUserBody: Encodable {
            let display_name: String?
            let role: String?
            let disabled: Bool?
            let username: String?
        }
        let body = try encoder.encode(
            UpdateUserBody(display_name: displayName, role: role, disabled: disabled, username: username)
        )
        let (data, _) = try await perform("PATCH", "/api/users/\(segment)", body: body, using: station)
        return try decode(StationUserMutationResponse.self, from: data)
    }

    public func setStationUserPassword(
        userID: String,
        password: String?,
        using station: ServerConnection
    ) async throws -> StationUserMutationResponse {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        guard let segment = userID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw SoundsibleError.transport("Could not encode user identifier.")
        }
        struct PasswordBody: Encodable { let password: String? }
        let body = try encoder.encode(PasswordBody(password: password))
        let (data, _) = try await perform("POST", "/api/users/\(segment)/password", body: body, using: station)
        return try decode(StationUserMutationResponse.self, from: data)
    }

    public func revokeStationUserSessions(userID: String, using station: ServerConnection) async throws {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        guard let segment = userID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw SoundsibleError.transport("Could not encode user identifier.")
        }
        _ = try await perform("DELETE", "/api/users/\(segment)/sessions", body: nil, using: station)
    }

    public func deleteStationUser(userID: String, using station: ServerConnection) async throws {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        guard let segment = userID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw SoundsibleError.transport("Could not encode user identifier.")
        }
        _ = try await perform("DELETE", "/api/users/\(segment)", body: nil, using: station)
    }

    public func stationInvites(using station: ServerConnection) async throws -> [StationInviteSummary] {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let (data, _) = try await perform("GET", "/api/invites", body: nil, using: station)
        return try decode(StationInvitesResponse.self, from: data).invites
    }

    public func createStationInvite(
        role: String = "member",
        using station: ServerConnection
    ) async throws -> StationInviteCreateResponse {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let body = try encoder.encode(["role": role])
        let (data, _) = try await perform("POST", "/api/invites", body: body, using: station)
        return try decode(StationInviteCreateResponse.self, from: data)
    }

    public func revokeStationInvite(inviteID: String, using station: ServerConnection) async throws {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        guard let segment = inviteID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw SoundsibleError.transport("Could not encode invitation identifier.")
        }
        _ = try await perform("DELETE", "/api/invites/\(segment)", body: nil, using: station)
    }
}
