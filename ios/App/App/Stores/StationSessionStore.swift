import Foundation
import SoundsibleContract
import SoundsibleCore

/// Which station this app is paired with, what that station's handshake
/// allows, and the account scope every station-bound feature runs in.
@MainActor
@Observable
final class StationSessionStore {
    enum Phase: Equatable {
        case checking
        case unpaired
        case paired(ServerConnection)
    }

    private(set) var phase: Phase = .checking
    private(set) var stationSession: StationSession?
    private(set) var stationFailure: String?
    var lastError: String?
    private(set) var pairingGeneration = UUID()

    let tokenStore: TokenStore

    init(tokenStore: TokenStore) {
        self.tokenStore = tokenStore
    }

    // MARK: - Transitions

    func beginPairing(_ connection: ServerConnection) {
        pairingGeneration = UUID()
        stationSession = nil
        stationFailure = nil
        phase = .paired(connection)
    }

    /// The same pairing under a rotated token.
    func rotate(to connection: ServerConnection) {
        pairingGeneration = UUID()
        phase = .paired(connection)
    }

    func endPairing() {
        stationSession = nil
        stationFailure = nil
        pairingGeneration = UUID()
        phase = .unpaired
    }

    func markUnpaired() {
        phase = .unpaired
    }

    func adopt(_ session: StationSession) {
        stationSession = session
        stationFailure = nil
    }

    func fail(_ message: String) {
        stationFailure = message
    }

    /// The pairing a piece of work started in is still the live one.
    func isCurrent(_ connection: ServerConnection, generation: UUID) -> Bool {
        !Task.isCancelled && pairingGeneration == generation
            && phase == .paired(connection) && tokenStore.load() == connection
    }

    // MARK: - Pairing & Account

    var pairedConnection: ServerConnection? {
        guard case let .paired(connection) = phase else { return nil }
        return connection
    }

    func cacheOwner(for connection: ServerConnection) -> String {
        CredentialHash.owner(for: connection)
    }

    var stationAccount: SessionAccount? {
        guard case let .compatible(session) = stationSession else { return nil }
        return session.account
    }

    var lyricsAccountID: String? {
        stationAccount?.id
    }

    var canWriteLibrary: Bool {
        stationAccount?.scopes.contains("library:write") == true
    }

    var isAdmin: Bool {
        capabilities.contains(.accountAdmin)
    }

    var canUseDj: Bool {
        capabilities.contains(.dj)
    }

    var capabilities: Set<Capability> {
        // Live community rooms (WebRTC) and Soundsible Classic are explicitly out of scope.
        stationSession?.capabilities(implemented: Self.implementedCapabilities) ?? []
    }

    private static let implementedCapabilities: Set<Capability> = [
        .remote, .pairedDeviceManagement, .downloads, .downloadQueue, .downloaderPreferences,
        .offline, .search, .youtubeSearchPages, .discover, .discoveryPages, .discoverySettings,
        .listeningEvents, .radio, .autoplay, .autoplaySettings, .dj, .podcasts, .podcastDirectory,
        .podcastCountrySettings, .lyrics, .lyricsRead, .playlistEditing, .playlistDuplication,
        .playlistReordering, .playlistArtwork, .trackMetadataEditing, .scrobbling, .accountAdmin,
        .playbackSettings, .libraryMaintenance, .subsonicAccess, .libraryMigration,
    ]

    // MARK: - Scopes

    /// The verified account on the live pairing.
    var accountScope: AccountScope? {
        stationAccount.map { AccountScope(generation: pairingGeneration, accountID: $0.id) }
    }

    var discoverySettingsScope: AccountScope? {
        capabilities.contains(.discoverySettings) ? accountScope : nil
    }

    var pairedDevicesScope: AccountScope? {
        guard canWriteLibrary, capabilities.contains(.pairedDeviceManagement) else { return nil }
        return accountScope
    }

    var downloaderPreferencesScope: AccountScope? {
        capabilities.contains(.downloaderPreferences) ? accountScope : nil
    }

    /// The podcast directory also opens for a station that needs no sign-in.
    var podcastDirectoryScope: AccountScope? {
        guard case let .compatible(session) = stationSession,
              capabilities.contains(.podcastDirectory) else { return nil }
        return AccountScope(generation: pairingGeneration, accountID: session.account?.id ?? "")
    }

    var remotePlaybackScope: AccountScope? {
        guard case .paired = phase,
              let account = stationAccount,
              account.scopes.contains("playback:control"),
              capabilities.contains(.remote) else { return nil }
        return accountScope
    }

    /// Search history belongs to the credential, so it is keyed by the cache owner.
    var searchHistoryOwner: String? {
        guard case let .paired(connection) = phase else { return nil }
        let owner = cacheOwner(for: connection)
        let available = stationSession == nil
            ? SearchHistoryStorage.supportsSearch(owner: owner)
            : capabilities.contains(.search)
        return available ? owner : nil
    }

    var availableTabs: [AppTabID] {
        AppTabID.allCases.filter { $0.isAvailable(in: self) }
    }
}
