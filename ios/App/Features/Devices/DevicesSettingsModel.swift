import Foundation
import SoundsibleContract
import SoundsibleCore

/// This device's name, the station's paired devices, pairing sessions that
/// show a code or QR, and approving a TV that asks to sign in.
@MainActor
@Observable
final class DevicesSettingsModel {
    var deviceName = DeviceIdentity.name

    var pairedDevices: [PairedDeviceSummary]?
    private(set) var loadingDevices = false
    private(set) var devicesFailed = false
    private(set) var revokeFailed = false
    var revocationTarget: PairedDeviceSummary?

    let sessionsRunner = SettingsActionRunner()
    var autoConfirmSession = true
    var activeQrSession: StationPairingSession?

    var tvCode = ""
    private(set) var tvLookup: TvAuthLookupResponse?
    private(set) var tvResultMessage: String?
    let tvRunner = SettingsActionRunner()

    private let deviceLoads = ScopedTask()
    private let isFixture: Bool
    private var app: AppModel?

    /// A model that already holds its devices (previews and snapshots) reads
    /// nothing from the station.
    init(fixture: [PairedDeviceSummary]? = nil) {
        pairedDevices = fixture
        isFixture = fixture != nil
    }

    func bind(_ app: AppModel) {
        self.app = app
    }

    var canLookupTv: Bool {
        !tvRunner.isWorking && !tvCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - This device

    func saveDeviceName() {
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != DeviceIdentity.name else { return }
        DeviceIdentity.name = trimmed
        app?.player.presence.announce()
    }

    // MARK: - Paired devices

    func refreshAll() async {
        if let owner = app?.session.pairedDevicesScope {
            await loadPairedDevices(owner: owner)
        }
        await loadPairingSessions()
    }

    func loadPairedDevices(owner: AccountScope) async {
        guard let app, !isFixture else { return }
        loadingDevices = true
        devicesFailed = false
        defer { loadingDevices = false }
        do {
            let store = app.accountSettings
            let loaded = try await deviceLoads.run(in: owner) { try await store.readPairedDevices(scope: owner) }
            guard app.session.pairedDevicesScope == owner else { return }
            pairedDevices = loaded
        } catch is CancellationError {
            return
        } catch {
            guard app.session.pairedDevicesScope == owner else { return }
            Log.network.error("Paired devices load failed: \(error.localizedDescription, privacy: .public)")
            devicesFailed = true
        }
    }

    func revoke(_ device: PairedDeviceSummary, owner: AccountScope) async {
        guard let app else { return }
        revokeFailed = false
        do {
            try await app.accountSettings.revokePairedDevice(device, scope: owner)
            if app.session.pairedConnection != nil {
                await loadPairedDevices(owner: owner)
            }
        } catch is CancellationError {
            return
        } catch {
            guard app.session.pairedDevicesScope == owner else { return }
            Log.network.error("Device revocation failed: \(error.localizedDescription, privacy: .public)")
            revokeFailed = true
        }
    }

    // MARK: - Pairing sessions

    func loadPairingSessions() async {
        guard let app, !isFixture, let station = app.session.pairedConnection, app.session.canWriteLibrary else { return }
        await sessionsRunner.perform(logLabel: "Pairing sessions load") {
            try await app.stationSettings.refreshPairingSessions(using: app.client, station: station)
        }
    }

    func createPairingSession() async {
        guard let app, let station = app.session.pairedConnection else { return }
        let autoConfirm = autoConfirmSession
        await sessionsRunner.perform(logLabel: "Create pairing session") { [self] in
            let created = try await app.client.createPairingSession(
                autoConfirm: autoConfirm,
                displayActive: true,
                using: station
            )
            try await app.stationSettings.refreshPairingSessions(using: app.client, station: station)
            activeQrSession = created
        }
    }

    func confirmSession(_ session: StationPairingSession) async {
        await mutateSession(logLabel: "Confirm pairing session") { app, station in
            _ = try await app.client.confirmPairingSession(sessionID: session.sessionId, using: station)
        }
    }

    func cancelSession(_ session: StationPairingSession) async {
        await mutateSession(logLabel: "Cancel pairing session") { app, station in
            _ = try await app.client.cancelPairingSession(sessionID: session.sessionId, using: station)
        }
    }

    private func mutateSession(
        logLabel: String,
        operation: @MainActor (AppModel, ServerConnection) async throws -> Void
    ) async {
        guard let app, let station = app.session.pairedConnection else { return }
        await sessionsRunner.perform(logLabel: logLabel) {
            try await operation(app, station)
            try await app.stationSettings.refreshPairingSessions(using: app.client, station: station)
        }
    }

    // MARK: - TV approval

    func lookupTv() async {
        guard let app, let station = app.session.pairedConnection else { return }
        tvResultMessage = nil
        let code = tvCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let succeeded = await tvRunner.perform(logLabel: "TV auth lookup") { [self] in
            tvLookup = try await app.client.tvAuthLookup(code: code, using: station)
        }
        if !succeeded {
            tvLookup = nil
        }
    }

    func decideTv(approve: Bool) async {
        guard let app, let station = app.session.pairedConnection, let lookup = tvLookup else { return }
        await tvRunner.perform(logLabel: "TV decision") { [self] in
            if approve {
                let res = try await app.client.tvAuthApprove(code: lookup.code, using: station)
                let accountName = app.session.stationAccount?.displayName ?? app.session.stationAccount?.username ?? ""
                tvResultMessage = StationMessages.main(
                    "tvApprove.approvedBody",
                    params: ["device": res.deviceName ?? lookup.deviceName, "name": accountName]
                )
            } else {
                _ = try await app.client.tvAuthDeny(code: lookup.code, using: station)
                tvResultMessage = StationMessages.main("tvApprove.deniedBody")
            }
            tvLookup = nil
            tvCode = ""
        }
    }
}
