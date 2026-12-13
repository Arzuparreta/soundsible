import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct ScrobbleSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(StationSettingsStore.self) private var stationSettings
    @Environment(\.openURL) private var openURL

    @State private var loading = false
    @State private var errorMessage: String?

    @State private var lbToken = ""
    @State private var lbServer = ""
    @State private var malojaServer = ""
    @State private var malojaToken = ""
    @State private var lfmApiKey = ""
    @State private var lfmApiSecret = ""
    @State private var confirmDisconnect: ScrobbleServiceStatus?

    private var connection: ServerConnection? {
        guard case let .paired(station) = model.phase else { return nil }
        return station
    }

    var body: some View {
        Form {
            if let status = stationSettings.scrobbleStatus {
                ForEach(status.services, id: \.service) { service in
                    serviceSection(service, customServers: status.customServers)
                }

                if model.isAdmin, let app = status.lastfmApp {
                    lastFmAdminSection(app)
                }

                Section {
                    Text(StationMessages.shell("scrobbling.whatNote"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    LabeledContent(
                        StationMessages.shell("scrobbling.countsAfter"),
                        value: StationMessages.shell("scrobbling.countsAfterValue")
                    )
                    LabeledContent(
                        StationMessages.shell("scrobbling.podcasts"),
                        value: StationMessages.shell("scrobbling.podcastsValue")
                    )
                } header: {
                    Text(StationMessages.shell("scrobbling.whatGroup"))
                }
            } else if loading {
                Section {
                    ProgressView(StationMessages.shell("common.loading"))
                }
            } else if let errorMessage {
                Section {
                    NoticeBanner(tone: .danger, message: errorMessage)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    Button(StationMessages.shell("common.retry")) { Task { await refresh() } }
                }
            }
        }
        .navigationTitle(StationMessages.shell("scrobbling.title"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
        .refreshable { await refresh() }
        .confirmationDialog(
            StationMessages.shell(
                "scrobbling.disconnectTitle",
                params: ["service": serviceDisplayName(confirmDisconnect?.service ?? .lastfm)]
            ),
            isPresented: Binding(
                get: { confirmDisconnect != nil },
                set: { if !$0 { confirmDisconnect = nil } }
            ),
            titleVisibility: .visible,
            presenting: confirmDisconnect
        ) { target in
            Button(StationMessages.shell("scrobbling.disconnect"), role: .destructive) {
                Task { await disconnect(target.service) }
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        } message: { target in
            if let pending = target.pending, pending > 0 {
                Text(StationMessages.shell("scrobbling.disconnectPending", params: ["count": "\(pending)"]))
            } else {
                Text(StationMessages.shell("scrobbling.disconnectMessage"))
            }
        }
    }

    @ViewBuilder
    private func serviceSection(_ item: ScrobbleServiceStatus, customServers: Bool) -> some View {
        Section {
            HStack {
                Text(serviceDisplayName(item.service))
                    .font(.headline)
                Spacer()
                serviceBadge(item)
            }

            if item.connected {
                connectedDetails(item)
            } else {
                connectControls(item, customServers: customServers)
            }

            if let err = item.error, !err.isEmpty {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text(serviceDisplayName(item.service))
        } footer: {
            Text(serviceNote(item.service))
        }
    }

    @ViewBuilder
    private func connectedDetails(_ item: ScrobbleServiceStatus) -> some View {
        let user = item.username ?? ""
        if let server = item.server, !server.isEmpty {
            Text(StationMessages.shell("scrobbling.connectedOn", params: ["name": user, "server": server]))
                .font(.subheadline)
        } else if !user.isEmpty {
            Text(StationMessages.shell("scrobbling.connectedAs", params: ["name": user]))
                .font(.subheadline)
        }

        Toggle(StationMessages.shell("scrobbling.send"), isOn: Binding(
            get: { item.enabled ?? true },
            set: { enabled in Task { await setEnabled(item.service, enabled: enabled) } }
        ))

        if let pending = item.pending, pending > 0 {
            LabeledContent(
                StationMessages.shell("scrobbling.status"),
                value: StationMessages.native("scrobble.pendingCount", params: ["n": "\(pending)"])
            )
            Button(StationMessages.shell("scrobbling.retryNow")) {
                Task { await retry(item.service) }
            }
        }

        if item.state == .reconnect {
            Text(StationMessages.shell("scrobbling.reconnectHint", params: ["service": serviceDisplayName(item.service)]))
                .font(.caption)
                .foregroundStyle(.orange)
        }

        Button(StationMessages.shell("scrobbling.disconnect"), role: .destructive) {
            confirmDisconnect = item
        }
    }

    @ViewBuilder
    private func connectControls(_ item: ScrobbleServiceStatus, customServers: Bool) -> some View {
        switch item.service {
        case .listenbrainz:
            SecureField(StationMessages.shell("scrobbling.userToken"), text: $lbToken)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if customServers {
                TextField(StationMessages.shell("scrobbling.listenbrainzOtherServer"), text: $lbServer)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            Button(StationMessages.shell("scrobbling.connect")) {
                Task { await connectListenBrainz() }
            }
            .disabled(lbToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        case .maloja:
            TextField(StationMessages.shell("scrobbling.serverAddress"), text: $malojaServer)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField(StationMessages.shell("scrobbling.apiKey"), text: $malojaToken)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(StationMessages.shell("scrobbling.connect")) {
                Task { await connectMaloja() }
            }
            .disabled(
                malojaServer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || malojaToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            )

        case .lastfm:
            if item.available == false {
                Text(StationMessages.shell("scrobbling.lastfmAskAdmin"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Button(StationMessages.shell("scrobbling.lastfmOpen")) {
                    Task { await authorizeLastFm() }
                }
                if item.authorizing == true {
                    Button(StationMessages.shell("scrobbling.lastfmFinish")) {
                        Task { await completeLastFm() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

        case .unknown:
            EmptyView()
        }
    }

    private func lastFmAdminSection(_ app: LastFmAppStatus) -> some View {
        Section {
            if app.fromEnvironment {
                Text(StationMessages.shell("scrobbling.fromEnvironment"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                TextField(StationMessages.shell("scrobbling.apiKey"), text: $lfmApiKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField(StationMessages.shell("scrobbling.sharedSecret"), text: $lfmApiSecret)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button(StationMessages.shell(app.configured ? "scrobbling.lastfmReplaceApp" : "scrobbling.lastfmAddApp")) {
                    Task { await saveLastFmApp() }
                }
                .disabled(lfmApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || lfmApiSecret.isEmpty)
                if app.configured {
                    Button(StationMessages.shell("scrobbling.removeLastfmApp"), role: .destructive) {
                        Task { await removeLastFmApp() }
                    }
                }
            }
        } header: {
            Text(StationMessages.shell("scrobbling.lastfmAppGroup"))
        } footer: {
            Text(StationMessages.shell("scrobbling.lastfmAppNote"))
        }
    }

    @ViewBuilder
    private func serviceBadge(_ item: ScrobbleServiceStatus) -> some View {
        if !item.connected {
            StatusTag(StationMessages.shell("common.close"), tone: .neutral)
        } else {
            switch item.state {
            case .ok:
                StatusTag(StationMessages.shell("scrobbling.stateOk"), tone: .success)
            case .retrying:
                StatusTag(
                    StationMessages.shell(
                        "scrobbling.stateRetrying",
                        params: ["count": "\(item.pending ?? 0)", "service": serviceDisplayName(item.service)]
                    ),
                    tone: .warning
                )
            case .reconnect:
                StatusTag(
                    StationMessages.shell("scrobbling.stateReconnect", params: ["count": "\(item.pending ?? 0)"]),
                    tone: .danger
                )
            default:
                StatusTag(StationMessages.shell("scrobbling.stateOk"), tone: .success)
            }
        }
    }

    private func serviceDisplayName(_ service: ScrobbleServiceId) -> String {
        switch service {
        case .listenbrainz: StationMessages.shell("scrobbling.listenbrainzLabel")
        case .maloja: StationMessages.shell("scrobbling.malojaLabel")
        case .lastfm: StationMessages.shell("scrobbling.lastfmLabel")
        case let .unknown(value): value
        }
    }

    private func serviceNote(_ service: ScrobbleServiceId) -> String {
        switch service {
        case .listenbrainz: StationMessages.shell("scrobbling.listenbrainzNote")
        case .maloja: StationMessages.shell("scrobbling.malojaNote")
        case .lastfm: StationMessages.shell("scrobbling.lastfmNote")
        case .unknown: ""
        }
    }

    private func refresh() async {
        guard let station = connection else { return }
        loading = true
        defer { loading = false }
        do {
            try await stationSettings.refreshScrobble(using: model.client, station: station)
            errorMessage = nil
        } catch {
            Log.network.error("Scrobble status load failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    private func connectListenBrainz() async {
        guard let station = connection else { return }
        let server = lbServer.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await model.client.connectListenBrainz(
                token: lbToken.trimmingCharacters(in: .whitespacesAndNewlines),
                server: server.isEmpty ? nil : server,
                using: station
            )
            lbToken = ""
            await refresh()
        } catch {
            Log.network.error("ListenBrainz connect failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    private func connectMaloja() async {
        guard let station = connection else { return }
        do {
            try await model.client.connectMaloja(
                server: malojaServer.trimmingCharacters(in: .whitespacesAndNewlines),
                token: malojaToken.trimmingCharacters(in: .whitespacesAndNewlines),
                using: station
            )
            malojaToken = ""
            await refresh()
        } catch {
            Log.network.error("Maloja connect failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    private func authorizeLastFm() async {
        guard let station = connection else { return }
        do {
            let url = try await model.client.authorizeLastFm(using: station)
            openURL(url)
            await refresh()
        } catch {
            Log.network.error("Last.fm authorize failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    private func completeLastFm() async {
        guard let station = connection else { return }
        do {
            try await model.client.completeLastFm(using: station)
            await refresh()
        } catch {
            Log.network.error("Last.fm complete failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    private func setEnabled(_ service: ScrobbleServiceId, enabled: Bool) async {
        guard let station = connection else { return }
        do {
            try await model.client.setScrobbleEnabled(service, enabled: enabled, using: station)
            await refresh()
        } catch {
            Log.network.error("Scrobble toggle failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    private func retry(_ service: ScrobbleServiceId) async {
        guard let station = connection else { return }
        do {
            try await model.client.retryScrobble(service, using: station)
            await refresh()
        } catch {
            Log.network.error("Scrobble retry failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    private func disconnect(_ service: ScrobbleServiceId) async {
        guard let station = connection else { return }
        do {
            try await model.client.disconnectScrobble(service, using: station)
            await refresh()
        } catch {
            Log.network.error("Scrobble disconnect failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    private func saveLastFmApp() async {
        guard let station = connection else { return }
        do {
            try await model.client.configureLastFmApp(
                apiKey: lfmApiKey.trimmingCharacters(in: .whitespacesAndNewlines),
                apiSecret: lfmApiSecret,
                using: station
            )
            lfmApiKey = ""
            lfmApiSecret = ""
            await refresh()
        } catch {
            Log.network.error("Last.fm app setup failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    private func removeLastFmApp() async {
        guard let station = connection else { return }
        do {
            try await model.client.clearLastFmApp(using: station)
            await refresh()
        } catch {
            Log.network.error("Last.fm app removal failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }
}
