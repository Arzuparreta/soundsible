import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct SubsonicSettingsView: View {
    var body: some View {
        ScreenHost(make: SubsonicSettingsModel.init) { SubsonicSettingsViewContent(screen: $0) }
    }
}

private struct SubsonicSettingsViewContent: View {
    @Environment(AppModel.self) private var app

    let screen: SubsonicSettingsModel
    @State private var confirmRotate = false
    @State private var confirmRevoke = false

    private var stationSettings: StationSettingsStore { app.stationSettings }

    var body: some View {
        List {
            if let station = app.session.pairedConnection {
                SettingsSection(StationMessages.main("subsonic.title"), footer: StationMessages.main("subsonic.note")) {
                    SettingsValueRow(StationMessages.main("subsonic.server"), value: station.baseURL.absoluteString)
                    SettingsActionRow(StationMessages.main("subsonic.copyServer")) {
                        screen.copy(station.baseURL.absoluteString)
                    }
                    if let user = stationSettings.subsonicStatus?.username ?? app.session.stationAccount?.username {
                        SettingsValueRow(StationMessages.main("subsonic.username"), value: user)
                    }
                }
            }

            if let status = stationSettings.subsonicStatus {
                passwordSection(status)
            } else if screen.loading {
                SettingsSection { SettingsLoadingRow() }
            }

            if screen.copied {
                SettingsSection { SettingsCaptionRow(StationMessages.native("common.done")) }
            }

            SettingsNoticeSection(notice: screen.runner.notice)
        }
        .settingsScreen(StationMessages.main("subsonic.title"))
        .task {
            screen.bind(app)
            await screen.refresh()
        }
        .refreshable { await screen.refresh() }
        .confirmationDialog(
            StationMessages.main("subsonic.replaceTitle"),
            isPresented: $confirmRotate,
            titleVisibility: .visible
        ) {
            Button(StationMessages.main("subsonic.regenerate"), role: .destructive) {
                Task { await screen.rotatePassword() }
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        } message: {
            Text(StationMessages.main("subsonic.replaceMessage"))
        }
        .confirmationDialog(
            StationMessages.main("subsonic.revokeTitle"),
            isPresented: $confirmRevoke,
            titleVisibility: .visible
        ) {
            Button(StationMessages.main("subsonic.revoke"), role: .destructive) {
                Task { await screen.revokePassword() }
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        } message: {
            Text(StationMessages.main("subsonic.revokeMessage"))
        }
    }

    private func passwordSection(_ status: SubsonicAccessStatus) -> some View {
        SettingsSection(StationMessages.main("subsonic.password"), footer: StationMessages.main("subsonic.passwordNote")) {
            if let password = screen.generatedPassword {
                FormNoticeBanner(tone: .info, message: StationMessages.main("subsonic.passwordShownOnceHint"))
                HStack {
                    Text(StationMessages.main("subsonic.password"))
                    Spacer()
                    Text(password).themedFont(.mono).textSelection(.enabled)
                }
                .settingsRowChrome()
                SettingsActionRow(StationMessages.main("subsonic.copyPassword")) {
                    screen.copy(password)
                }
            }

            SettingsActionRow(StationMessages.main(status.configured ? "subsonic.regenerate" : "subsonic.generate")) {
                if status.configured {
                    confirmRotate = true
                } else {
                    Task { await screen.rotatePassword() }
                }
            }

            if status.configured {
                if let lastUsed = status.lastUsedAt {
                    SettingsValueRow(StationMessages.main("subsonic.lastUsed"), value: lastUsed)
                }
                if let lastClient = status.lastClient {
                    SettingsValueRow(StationMessages.main("subsonic.lastClient"), value: lastClient)
                }
                SettingsActionRow(StationMessages.main("subsonic.revoke"), role: .destructive) {
                    confirmRevoke = true
                }
            }
        }
    }
}
