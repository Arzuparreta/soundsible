import Foundation
import SoundsibleContract

extension SoundsibleClient {
    /// Sign in with a station username and password to receive a revocable Bearer session.
    public func login(
        baseURL: URL,
        username: String,
        password: String,
        deviceName: String,
        deviceType: String = "ios"
    ) async throws -> SessionAuthResponse {
        struct LoginBody: Encodable {
            let username: String
            let password: String
            let device_name: String
            let device_type: String
        }
        let body = try encoder.encode(
            LoginBody(username: username, password: password, device_name: deviceName, device_type: deviceType)
        )
        let (data, _) = try await performPublic("POST", path: "/api/v1/session/login", baseURL: baseURL, body: body)
        return try decode(SessionAuthResponse.self, from: data)
    }

    /// Preview an invitation link before asking the listener to pick a username and password.
    public func previewInvite(baseURL: URL, token: String) async throws -> StationInvitePreviewResponse {
        guard let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw SoundsibleError.transport("Could not encode the invitation token.")
        }
        let (data, _) = try await performPublic("GET", path: "/api/invites/\(encoded)/preview", baseURL: baseURL)
        return try decode(StationInvitePreviewResponse.self, from: data)
    }

    /// Redeem an invitation token and open a revocable Bearer session for the new account.
    public func acceptInvite(
        baseURL: URL,
        token: String,
        username: String,
        password: String,
        deviceName: String,
        deviceType: String = "ios"
    ) async throws -> SessionAuthResponse {
        struct InviteAcceptBody: Encodable {
            let token: String
            let username: String
            let password: String
            let device_name: String
            let device_type: String
        }
        let body = try encoder.encode(
            InviteAcceptBody(
                token: token,
                username: username,
                password: password,
                device_name: deviceName,
                device_type: deviceType
            )
        )
        let (data, _) = try await performPublic(
            "POST", path: "/api/v1/session/invite-accept", baseURL: baseURL, body: body
        )
        return try decode(SessionAuthResponse.self, from: data)
    }

    /// Update the signed-in account's display name and/or username.
    public func updateProfile(
        displayName: String?,
        username: String?,
        using station: ServerConnection
    ) async throws -> StationUserSummary {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        struct ProfileBody: Encodable {
            let display_name: String?
            let username: String?
        }
        struct ProfileResponse: Decodable {
            let user: StationUserSummary
        }
        let body = try encoder.encode(ProfileBody(display_name: displayName, username: username))
        let (data, _) = try await perform("POST", "/api/auth/profile", body: body, using: station)
        return try decode(ProfileResponse.self, from: data).user
    }

    /// Change the signed-in account's password and mint a replacement Bearer session.
    public func changePassword(
        currentPassword: String?,
        newPassword: String,
        deviceName: String,
        deviceType: String = "ios",
        using station: ServerConnection
    ) async throws -> SessionAuthResponse {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        struct PasswordBody: Encodable {
            let current_password: String?
            let new_password: String
            let device_name: String
            let device_type: String
        }
        let body = try encoder.encode(
            PasswordBody(
                current_password: currentPassword,
                new_password: newPassword,
                device_name: deviceName,
                device_type: deviceType
            )
        )
        let (data, _) = try await perform("POST", "/api/v1/session/password", body: body, using: station)
        return try decode(SessionAuthResponse.self, from: data)
    }

    /// Revoke the current Bearer token on the station.
    public func logout(using station: ServerConnection) async throws {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        _ = try await perform("POST", "/api/v1/session/logout", body: Data("{}".utf8), using: station)
    }

    /// Read the account's synchronized playback defaults (`autoplay_enabled`, `volume_leveling`, `dj_mixing`).
    public func playbackSettings(using station: ServerConnection) async throws -> PlaybackSettingsResponse {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        return try await get("/api/v1/session/playback-settings", using: station)
    }

    public func setVolumeLeveling(_ enabled: Bool, using station: ServerConnection) async throws {
        try await setPlaybackToggle(.setVolumeLeveling, enabled: enabled, label: "Volume Leveling", using: station)
    }

    public func setDjMixing(_ enabled: Bool, using station: ServerConnection) async throws {
        try await setPlaybackToggle(.setDjMixing, enabled: enabled, label: "DJ Mixing", using: station)
    }

    private func setPlaybackToggle(
        _ verb: CommandVerb,
        enabled: Bool,
        label: String,
        using station: ServerConnection
    ) async throws {
        let ref: Ref = "station:playback"
        let result = try await sendCommand(verb, CommandRequest(ref: ref, enabled: enabled), using: station)
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        guard result.verb == verb, result.ref == ref,
              result.status == .done || result.status == .unchanged else {
            throw SoundsibleError.transport("The station did not save the \(label) setting.")
        }
    }

    // MARK: - Updates and first-party components

    public func stationUpdates(using station: ServerConnection) async throws -> StationUpdatesStatus {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        return try await get("/api/updates", using: station)
    }

    public func checkStationUpdates(using station: ServerConnection) async throws -> StationUpdatesStatus {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        let (data, _) = try await perform("POST", "/api/updates/check", body: Data("{}".utf8), using: station)
        return try decode(StationUpdatesStatus.self, from: data)
    }

    public func applyStationUpdate(using station: ServerConnection) async throws -> String? {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        struct ApplyResponse: Decodable {
            let version: String?
        }
        let (data, _) = try await perform("POST", "/api/updates/apply", body: Data("{}".utf8), using: station)
        return try decode(ApplyResponse.self, from: data).version
    }

    public func stationComponents(using station: ServerConnection) async throws -> StationComponentsStatus {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        return try await get("/api/components", using: station)
    }

    public func installStationComponent(_ componentID: String, using station: ServerConnection) async throws -> StationComponentsStatus {
        try await mutateStationComponent(method: "POST", componentID: componentID, suffix: "install", body: nil, using: station)
    }

    public func uninstallStationComponent(_ componentID: String, using station: ServerConnection) async throws -> StationComponentsStatus {
        try await mutateStationComponent(method: "POST", componentID: componentID, suffix: "uninstall", body: nil, using: station)
    }

    public func deleteStationComponentData(_ componentID: String, using station: ServerConnection) async throws -> StationComponentsStatus {
        try await mutateStationComponent(
            method: "DELETE",
            componentID: componentID,
            suffix: "data",
            body: Data("{\"confirm\":true}".utf8),
            using: station
        )
    }

    private func mutateStationComponent(
        method: String,
        componentID: String,
        suffix: String,
        body: Data?,
        using station: ServerConnection
    ) async throws -> StationComponentsStatus {
        try Task.checkCancellation()
        guard station == connection else { throw CancellationError() }
        guard let segment = componentID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw SoundsibleError.transport("Could not encode component identifier.")
        }
        let (data, _) = try await perform(method, "/api/components/\(segment)/\(suffix)", body: body, using: station)
        return try decode(StationComponentsStatus.self, from: data)
    }
}
