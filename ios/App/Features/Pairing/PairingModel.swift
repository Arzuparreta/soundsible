import Foundation
import SoundsibleContract
import SoundsibleCore

/// How a person connects: with a pairing code, an account, an invitation or a
/// device token.
enum PairingEntryMode: String, CaseIterable, Identifiable {
    case code
    case signIn
    case invite
    case token

    var id: String { rawValue }

    var title: String {
        switch self {
        case .code: StationMessages.native("auth.pairCode")
        case .signIn: StationMessages.native("auth.signIn")
        case .invite: StationMessages.native("auth.invite")
        case .token: StationMessages.native("auth.manualToken")
        }
    }

    /// The line under the brand that says what the mode asks for.
    var blurb: String {
        switch self {
        case .signIn: StationMessages.shell("login.blurb")
        case .invite: StationMessages.shell("invite.blurb")
        case .code: StationMessages.native("auth.pairFooter")
        case .token: StationMessages.native("auth.manualFooter")
        }
    }
}

/// Pairing with a station, signing in and accepting an invite: the form's
/// state and rules, and the calls that turn it into a credential. A credential
/// that works is handed to the composition root, which adopts it.
@MainActor
@Observable
final class PairingModel {
    // MARK: - Form

    var entryMode: PairingEntryMode = .code {
        didSet { if entryMode != oldValue { clearErrors() } }
    }
    var serverAddress = ""
    var code = ""
    var username = ""
    var password = ""
    var repeatPassword = ""
    var showPassword = false
    var inviteInput = "" {
        didSet {
            guard inviteInput != oldValue else { return }
            if let parsed = InviteLinkParser.parse(inviteInput), let base = parsed.baseURL,
               serverAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                serverAddress = base.absoluteString
            }
            inviteValid = nil
        }
    }
    var manualToken = ""
    private(set) var inviteValid: Bool?
    private(set) var isCheckingInvite = false
    private(set) var isWorking = false
    private(set) var localValidationError: String?
    private(set) var authBusy = false

    private let session: StationSessionStore
    private let client: SoundsibleClient
    private let offline: OfflineStore
    /// Adopts a working credential and reports whether the station accepted it.
    @ObservationIgnored var adopt: ((ServerConnection) async -> Bool)?

    init(session: StationSessionStore, client: SoundsibleClient, offline: OfflineStore) {
        self.session = session
        self.client = client
        self.offline = offline
    }

    // MARK: - What the form allows

    /// What went wrong, for the notice under the fields.
    var errorMessage: String? { localValidationError ?? session.lastError }

    var normalizedURL: URL? { Self.normalizeServerURL(serverAddress) }

    private var trimmedUsername: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }

    var resolvedInviteToken: String {
        InviteLinkParser.parse(inviteInput)?.token ?? inviteInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var canPairCode: Bool {
        normalizedURL != nil && !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var canSignIn: Bool {
        normalizedURL != nil && !trimmedUsername.isEmpty && !password.isEmpty
    }

    var canVerifyInvite: Bool {
        normalizedURL != nil && !resolvedInviteToken.isEmpty && !isCheckingInvite && !isWorking
    }

    var canRedeemInvite: Bool {
        normalizedURL != nil && !resolvedInviteToken.isEmpty && !trimmedUsername.isEmpty
            && !password.isEmpty && password == repeatPassword
    }

    var canConnectManually: Bool {
        normalizedURL != nil && !manualToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether the mode's main button can be pressed.
    var canSubmit: Bool {
        guard !isWorking else { return false }
        switch entryMode {
        case .code: return canPairCode
        case .signIn: return canSignIn
        case .invite: return inviteValid != false && canRedeemInvite
        case .token: return canConnectManually
        }
    }

    var submitTitle: String {
        switch entryMode {
        case .code: StationMessages.native("auth.pairCode")
        case .signIn: StationMessages.shell(isWorking ? "login.signingIn" : "login.signIn")
        case .invite: StationMessages.shell(isWorking ? "invite.creating" : "invite.create")
        case .token: StationMessages.native("auth.manualConnect")
        }
    }

    static func normalizeServerURL(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://\(text)" }
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), url.host != nil else { return nil }
        return url
    }

    // MARK: - Form actions

    func clearErrors() {
        session.lastError = nil
        localValidationError = nil
    }

    /// Runs the main button of the current mode.
    func submit() async {
        switch entryMode {
        case .code: await pairWithCode()
        case .signIn: await signIn()
        case .invite: await redeemInvite()
        case .token: await connectManually()
        }
    }

    /// Takes what the inbox is holding: an invitation or a pairing payload.
    func consumePending(from inbox: DeepLinkInbox) {
        if let invite = inbox.pendingInvite {
            inbox.pendingInvite = nil
            entryMode = .invite
            inviteInput = invite.token
            if let base = invite.baseURL { serverAddress = base.absoluteString }
            if normalizedURL != nil { Task { await verifyInvite() } }
            return
        }
        if let payload = inbox.pendingPairPayload {
            inbox.pendingPairPayload = nil
            apply(payload)
        }
    }

    func handleScanned(_ scanned: String) {
        if let payload = PairingPayload.parse(scanned) {
            apply(payload)
        } else if let parsed = InviteLinkParser.parse(scanned) {
            entryMode = .invite
            inviteInput = parsed.token
            if let base = parsed.baseURL { serverAddress = base.absoluteString }
            Task { await verifyInvite() }
        } else {
            session.lastError = StationMessages.native("auth.invalidQR")
        }
    }

    private func apply(_ payload: PairingPayload) {
        entryMode = .code
        code = payload.code
        if let base = payload.baseURL { serverAddress = base.absoluteString }
        if normalizedURL != nil { Task { await pairWithCode() } }
    }

    private func work(_ body: () async -> Void) async {
        localValidationError = nil
        isWorking = true
        defer { isWorking = false }
        await body()
    }

    func pairWithCode() async {
        guard let url = normalizedURL else { return }
        await work { _ = await pair(baseURL: url, code: code.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    func signIn() async {
        guard let url = normalizedURL else { return }
        await work {
            if await login(baseURL: url, username: trimmedUsername, password: password) == false {
                Log.lifecycle.warning("Credential sign-in did not complete")
            }
        }
    }

    func verifyInvite() async {
        guard let url = normalizedURL else { return }
        let token = resolvedInviteToken
        guard !token.isEmpty else { return }
        localValidationError = nil
        isCheckingInvite = true
        defer { isCheckingInvite = false }
        do {
            let preview = try await client.previewInvite(baseURL: url, token: token)
            inviteValid = preview.valid
            if !preview.valid { localValidationError = StationMessages.shell("invite.invalidBlurb") }
        } catch {
            Log.network.error("Invite preview failed: \(error.localizedDescription, privacy: .public)")
            inviteValid = nil
            localValidationError = error.localizedDescription
        }
    }

    func redeemInvite() async {
        guard let url = normalizedURL else { return }
        guard password == repeatPassword else {
            localValidationError = StationMessages.shell("password.mismatch")
            return
        }
        await work {
            _ = await acceptInvite(baseURL: url, token: resolvedInviteToken, username: trimmedUsername, password: password)
        }
    }

    func connectManually() async {
        guard let url = normalizedURL else { return }
        await work {
            _ = await pairManually(baseURL: url, token: manualToken.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    // MARK: - Calls

    private var coordinator: PairingCoordinator {
        PairingCoordinator(client: client, tokenStore: session.tokenStore)
    }

    func pair(baseURL: URL, code: String) async -> Bool {
        await attempt {
            try await self.coordinator.pair(
                baseURL: baseURL,
                code: code,
                deviceName: DeviceIdentity.name
            )
        }
    }

    func pairManually(baseURL: URL, token: String) async -> Bool {
        await attempt {
            try await self.coordinator.pairManually(baseURL: baseURL, token: token)
        }
    }

    @discardableResult
    func login(baseURL: URL, username: String, password: String) async -> Bool {
        authBusy = true
        defer { authBusy = false }
        return await attempt {
            let auth = try await self.client.login(
                baseURL: baseURL,
                username: username,
                password: password,
                deviceName: DeviceIdentity.name
            )
            let connection = ServerConnection(baseURL: baseURL, token: auth.token)
            try self.session.tokenStore.save(connection)
            return .paired(connection)
        }
    }

    @discardableResult
    func acceptInvite(baseURL: URL, token: String, username: String, password: String) async -> Bool {
        authBusy = true
        defer { authBusy = false }
        return await attempt {
            let auth = try await self.client.acceptInvite(
                baseURL: baseURL,
                token: token,
                username: username,
                password: password,
                deviceName: DeviceIdentity.name
            )
            let connection = ServerConnection(baseURL: baseURL, token: auth.token)
            try self.session.tokenStore.save(connection)
            return .paired(connection)
        }
    }

    private func attempt(_ work: () async throws -> PairingOutcome) async -> Bool {
        offline.retireUnclaimedLegacyCopies()
        session.lastError = nil
        do {
            switch try await work() {
            case let .paired(connection):
                UserDefaults.standard.set("retired", forKey: PreferenceKeys.browseCacheOwner)
                return await adopt?(connection) ?? false
            case .awaitingOwnerConfirmation:
                session.lastError = """
                    Your Soundsible accepted the code but is waiting for you to \
                    confirm. Open the pairing sheet on your Soundsible and scan \
                    again — that turns on the confirmation this app needs.
                    """
                return false
            }
        } catch {
            let message = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
            session.lastError = message
            Log.lifecycle.error("Pairing failed: \(message, privacy: .public)")
            return false
        }
    }
}
