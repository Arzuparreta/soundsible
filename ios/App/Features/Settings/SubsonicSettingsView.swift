import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
import UIKit

struct SubsonicSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(StationSettingsStore.self) private var stationSettings

    @State private var loading = false
    @State private var runner = SettingsActionRunner()
    @State private var generatedPassword: String?
    @State private var confirmRotate = false
    @State private var confirmRevoke = false
    @State private var copiedFlag = false

    var body: some View {
        Form {
            if let station = model.session.pairedConnection {
                Section {
                    LabeledContent(StationMessages.main("subsonic.server")) {
                        Text(station.baseURL.absoluteString)
                            .textSelection(.enabled)
                    }
                    Button(StationMessages.main("subsonic.copyServer")) {
                        UIPasteboard.general.string = station.baseURL.absoluteString
                        copiedFlag = true
                    }
                    if let user = stationSettings.subsonicStatus?.username ?? model.session.stationAccount?.username {
                        LabeledContent(StationMessages.main("subsonic.username"), value: user)
                    }
                } header: {
                    Text(StationMessages.main("subsonic.title"))
                } footer: {
                    Text(StationMessages.main("subsonic.note"))
                }
            }

            if let status = stationSettings.subsonicStatus {
                Section {
                    if let password = generatedPassword {
                        FormNoticeBanner(tone: .info, message: StationMessages.main("subsonic.passwordShownOnceHint"))
                        LabeledContent(StationMessages.main("subsonic.password")) {
                            Text(password)
                                .font(.body.monospaced())
                                .textSelection(.enabled)
                        }
                        Button(StationMessages.main("subsonic.copyPassword")) {
                            UIPasteboard.general.string = password
                            copiedFlag = true
                        }
                    }

                    Button(StationMessages.main(status.configured ? "subsonic.regenerate" : "subsonic.generate")) {
                        if status.configured {
                            confirmRotate = true
                        } else {
                            Task { await rotatePassword() }
                        }
                    }

                    if status.configured {
                        if let lastUsed = status.lastUsedAt {
                            LabeledContent(StationMessages.main("subsonic.lastUsed"), value: lastUsed)
                        }
                        if let lastClient = status.lastClient {
                            LabeledContent(StationMessages.main("subsonic.lastClient"), value: lastClient)
                        }
                        Button(StationMessages.main("subsonic.revoke"), role: .destructive) {
                            confirmRevoke = true
                        }
                    }
                } header: {
                    Text(StationMessages.main("subsonic.password"))
                } footer: {
                    Text(StationMessages.main("subsonic.passwordNote"))
                }
            } else if loading {
                Section {
                    ProgressView(StationMessages.shell("common.loading"))
                }
            }

            if copiedFlag {
                Section {
                    Text(StationMessages.native("common.done"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            SettingsNoticeSection(notice: runner.notice)
        }
        .navigationTitle(StationMessages.main("subsonic.title"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
        .refreshable { await refresh() }
        .confirmationDialog(
            StationMessages.main("subsonic.replaceTitle"),
            isPresented: $confirmRotate,
            titleVisibility: .visible
        ) {
            Button(StationMessages.main("subsonic.regenerate"), role: .destructive) {
                Task { await rotatePassword() }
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
                Task { await revokePassword() }
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        } message: {
            Text(StationMessages.main("subsonic.revokeMessage"))
        }
    }

    private func refresh() async {
        guard let station = model.session.pairedConnection else { return }
        loading = true
        defer { loading = false }
        await runner.perform(logLabel: "Subsonic status load") {
            try await stationSettings.refreshSubsonic(using: model.client, station: station)
        }
    }

    private func rotatePassword() async {
        guard let station = model.session.pairedConnection else { return }
        copiedFlag = false
        await runner.perform(logLabel: "Subsonic password rotation") {
            try await stationSettings.rotateSubsonic(using: model.client, station: station)
            generatedPassword = stationSettings.subsonicStatus?.password
        }
    }

    private func revokePassword() async {
        guard let station = model.session.pairedConnection else { return }
        generatedPassword = nil
        await runner.perform(logLabel: "Subsonic password revocation") {
            try await stationSettings.revokeSubsonic(using: model.client, station: station)
        }
    }
}
