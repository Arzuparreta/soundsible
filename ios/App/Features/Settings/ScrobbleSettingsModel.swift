import Foundation
import SoundsibleContract
import SoundsibleCore

/// Scrobbling services: their status, connection fields and every write.
@MainActor
@Observable
final class ScrobbleSettingsModel {
    private(set) var loading = false
    var lbToken = ""
    var lbServer = ""
    var malojaServer = ""
    var malojaToken = ""
    var lfmApiKey = ""
    var lfmApiSecret = ""
    var confirmDisconnect: ScrobbleServiceStatus?
    let runner = SettingsActionRunner()

    private var app: AppModel?

    func bind(_ app: AppModel) {
        self.app = app
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var canConnectListenBrainz: Bool { !Self.trimmed(lbToken).isEmpty }
    var canConnectMaloja: Bool { !Self.trimmed(malojaServer).isEmpty && !Self.trimmed(malojaToken).isEmpty }
    var canSaveLastFmApp: Bool { !Self.trimmed(lfmApiKey).isEmpty && !lfmApiSecret.isEmpty }

    func refresh() async {
        guard let app, let station = app.session.pairedConnection else { return }
        loading = true
        defer { loading = false }
        await runner.perform(logLabel: "Scrobble status load") {
            try await app.stationSettings.refreshScrobble(using: app.client, station: station)
        }
    }

    func connectListenBrainz() async {
        let server = Self.trimmed(lbServer)
        let token = Self.trimmed(lbToken)
        await mutate(logLabel: "ListenBrainz connect") { [self] client, station in
            try await client.connectListenBrainz(token: token, server: server.isEmpty ? nil : server, using: station)
            lbToken = ""
        }
    }

    func connectMaloja() async {
        let server = Self.trimmed(malojaServer)
        let token = Self.trimmed(malojaToken)
        await mutate(logLabel: "Maloja connect") { [self] client, station in
            try await client.connectMaloja(server: server, token: token, using: station)
            malojaToken = ""
        }
    }

    /// Starts Last.fm authorisation and returns the page to open, if it began.
    func authorizeLastFm() async -> URL? {
        var url: URL?
        await mutate(logLabel: "Last.fm authorize") { client, station in
            url = try await client.authorizeLastFm(using: station)
        }
        return url
    }

    func completeLastFm() async {
        await mutate(logLabel: "Last.fm complete") { client, station in
            try await client.completeLastFm(using: station)
        }
    }

    func setEnabled(_ service: ScrobbleServiceId, enabled: Bool) async {
        await mutate(logLabel: "Scrobble toggle") { client, station in
            try await client.setScrobbleEnabled(service, enabled: enabled, using: station)
        }
    }

    func retry(_ service: ScrobbleServiceId) async {
        await mutate(logLabel: "Scrobble retry") { client, station in
            try await client.retryScrobble(service, using: station)
        }
    }

    func disconnect(_ service: ScrobbleServiceId) async {
        await mutate(logLabel: "Scrobble disconnect") { client, station in
            try await client.disconnectScrobble(service, using: station)
        }
    }

    func saveLastFmApp() async {
        let key = Self.trimmed(lfmApiKey)
        let secret = lfmApiSecret
        await mutate(logLabel: "Last.fm app setup") { [self] client, station in
            try await client.configureLastFmApp(apiKey: key, apiSecret: secret, using: station)
            lfmApiKey = ""
            lfmApiSecret = ""
        }
    }

    func removeLastFmApp() async {
        await mutate(logLabel: "Last.fm app removal") { client, station in
            try await client.clearLastFmApp(using: station)
        }
    }

    private func mutate(
        logLabel: String,
        operation: @MainActor (SoundsibleClient, ServerConnection) async throws -> Void
    ) async {
        guard let app, let station = app.session.pairedConnection else { return }
        let succeeded = await runner.perform(logLabel: logLabel) {
            try await operation(app.client, station)
        }
        if succeeded {
            await refresh()
        }
    }
}
