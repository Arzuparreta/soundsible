import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct ScrobbleSettingsView: View {
    var body: some View {
        ScreenHost(make: ScrobbleSettingsModel.init) { ScrobbleSettingsViewContent(screen: $0) }
    }
}

private struct ScrobbleSettingsViewContent: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL

    let screen: ScrobbleSettingsModel

    private var stationSettings: StationSettingsStore { app.stationSettings }

    var body: some View {
        @Bindable var form = screen
        List {
            if let status = stationSettings.scrobbleStatus {
                ForEach(status.services, id: \.service) { service in
                    serviceSection(service, customServers: status.customServers)
                }

                if app.session.isAdmin, let lastFmApp = status.lastfmApp {
                    lastFmAdminSection(lastFmApp)
                }

                SettingsSection(StationMessages.shell("scrobbling.whatGroup")) {
                    SettingsCaptionRow(StationMessages.shell("scrobbling.whatNote"))
                    SettingsValueRow(
                        StationMessages.shell("scrobbling.countsAfter"),
                        value: StationMessages.shell("scrobbling.countsAfterValue")
                    )
                    SettingsValueRow(
                        StationMessages.shell("scrobbling.podcasts"),
                        value: StationMessages.shell("scrobbling.podcastsValue")
                    )
                }
            } else if screen.loading {
                SettingsSection { SettingsLoadingRow() }
            }

            SettingsNoticeSection(notice: screen.runner.notice)
            if stationSettings.scrobbleStatus == nil && !screen.loading && screen.runner.errorMessage != nil {
                SettingsSection {
                    SettingsActionRow(StationMessages.shell("common.retry")) { Task { await screen.refresh() } }
                }
            }
        }
        .settingsScreen(StationMessages.shell("scrobbling.title"))
        .task {
            screen.bind(app)
            await screen.refresh()
        }
        .refreshable { await screen.refresh() }
        .confirmationDialog(
            StationMessages.shell(
                "scrobbling.disconnectTitle",
                params: ["service": serviceDisplayName(screen.confirmDisconnect?.service ?? .lastfm)]
            ),
            isPresented: .isPresent($form.confirmDisconnect),
            titleVisibility: .visible,
            presenting: screen.confirmDisconnect
        ) { target in
            Button(StationMessages.shell("scrobbling.disconnect"), role: .destructive) {
                Task { await screen.disconnect(target.service) }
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

    private func serviceSection(_ item: ScrobbleServiceStatus, customServers: Bool) -> some View {
        SettingsSection(serviceDisplayName(item.service), footer: serviceNote(item.service)) {
            HStack {
                Text(serviceDisplayName(item.service)).themedFont(.title, weight: .semibold)
                Spacer()
                serviceBadge(item)
            }
            .settingsRowChrome()

            if item.connected {
                connectedDetails(item)
            } else {
                connectControls(item, customServers: customServers)
            }

            if let err = item.error, !err.isEmpty {
                Text(err).themedFont(.caption, ink: .danger).settingsRowChrome()
            }
        }
    }

    @ViewBuilder
    private func connectedDetails(_ item: ScrobbleServiceStatus) -> some View {
        let user = item.username ?? ""
        if let server = item.server, !server.isEmpty {
            SettingsCaptionRow(StationMessages.shell("scrobbling.connectedOn", params: ["name": user, "server": server]))
        } else if !user.isEmpty {
            SettingsCaptionRow(StationMessages.shell("scrobbling.connectedAs", params: ["name": user]))
        }

        SettingsToggleRow(StationMessages.shell("scrobbling.send"), isOn: Binding(
            get: { item.enabled ?? true },
            set: { enabled in Task { await screen.setEnabled(item.service, enabled: enabled) } }
        ))

        if let pending = item.pending, pending > 0 {
            SettingsValueRow(
                StationMessages.shell("scrobbling.status"),
                value: StationMessages.native("scrobble.pendingCount", params: ["n": "\(pending)"])
            )
            SettingsActionRow(StationMessages.shell("scrobbling.retryNow")) {
                Task { await screen.retry(item.service) }
            }
        }

        if item.state == .reconnect {
            Text(StationMessages.shell("scrobbling.reconnectHint", params: ["service": serviceDisplayName(item.service)]))
                .themedFont(.caption, ink: .warning)
                .settingsRowChrome()
        }

        SettingsActionRow(StationMessages.shell("scrobbling.disconnect"), role: .destructive) {
            screen.confirmDisconnect = item
        }
    }

    @ViewBuilder
    private func connectControls(_ item: ScrobbleServiceStatus, customServers: Bool) -> some View {
        @Bindable var form = screen
        switch item.service {
        case .listenbrainz:
            SecureField(StationMessages.shell("scrobbling.userToken"), text: $form.lbToken)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .settingsRowChrome()
            if customServers {
                SettingsFieldRow(placeholder: StationMessages.shell("scrobbling.listenbrainzOtherServer"), text: $form.lbServer)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            SettingsActionRow(StationMessages.shell("scrobbling.connect")) {
                Task { await screen.connectListenBrainz() }
            }
            .disabled(!screen.canConnectListenBrainz)

        case .maloja:
            SettingsFieldRow(placeholder: StationMessages.shell("scrobbling.serverAddress"), text: $form.malojaServer)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField(StationMessages.shell("scrobbling.apiKey"), text: $form.malojaToken)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .settingsRowChrome()
            SettingsActionRow(StationMessages.shell("scrobbling.connect")) {
                Task { await screen.connectMaloja() }
            }
            .disabled(!screen.canConnectMaloja)

        case .lastfm:
            if item.available == false {
                SettingsCaptionRow(StationMessages.shell("scrobbling.lastfmAskAdmin"))
            } else {
                SettingsActionRow(StationMessages.shell("scrobbling.lastfmOpen")) {
                    Task {
                        if let url = await screen.authorizeLastFm() { openURL(url) }
                    }
                }
                if item.authorizing == true {
                    SettingsActionRow(StationMessages.shell("scrobbling.lastfmFinish")) {
                        Task { await screen.completeLastFm() }
                    }
                }
            }

        case .unknown:
            EmptyView()
        }
    }

    private func lastFmAdminSection(_ lastFmApp: LastFmAppStatus) -> some View {
        @Bindable var form = screen
        return SettingsSection(
            StationMessages.shell("scrobbling.lastfmAppGroup"),
            footer: StationMessages.shell("scrobbling.lastfmAppNote")
        ) {
            if lastFmApp.fromEnvironment {
                SettingsCaptionRow(StationMessages.shell("scrobbling.fromEnvironment"))
            } else {
                SettingsFieldRow(placeholder: StationMessages.shell("scrobbling.apiKey"), text: $form.lfmApiKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField(StationMessages.shell("scrobbling.sharedSecret"), text: $form.lfmApiSecret)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .settingsRowChrome()
                SettingsActionRow(StationMessages.shell(lastFmApp.configured ? "scrobbling.lastfmReplaceApp" : "scrobbling.lastfmAddApp")) {
                    Task { await screen.saveLastFmApp() }
                }
                .disabled(!screen.canSaveLastFmApp)
                if lastFmApp.configured {
                    SettingsActionRow(StationMessages.shell("scrobbling.removeLastfmApp"), role: .destructive) {
                        Task { await screen.removeLastFmApp() }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func serviceBadge(_ item: ScrobbleServiceStatus) -> some View {
        if !item.connected {
            StatusTag(StationMessages.shell("common.close"), tone: .neutral)
        } else {
            switch item.state {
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
}
