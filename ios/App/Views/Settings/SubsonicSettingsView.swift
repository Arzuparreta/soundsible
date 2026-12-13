import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
import UIKit

struct SubsonicSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(StationSettingsStore.self) private var stationSettings

    @State private var loading = false
    @State private var errorMessage: String?
    @State private var generatedPassword: String?
    @State private var confirmRotate = false
    @State private var confirmRevoke = false
    @State private var copiedFlag = false

    private var connection: ServerConnection? {
        guard case let .paired(station) = model.phase else { return nil }
        return station
    }

    var body: some View {
        Form {
            if let station = connection {
                Section {
                    LabeledContent(StationMessages.main("subsonic.server")) {
                        Text(station.baseURL.absoluteString)
                            .textSelection(.enabled)
                    }
                    Button(StationMessages.main("subsonic.copyServer")) {
                        UIPasteboard.general.string = station.baseURL.absoluteString
                        copiedFlag = true
                    }
                    if let user = stationSettings.subsonicStatus?.username ?? model.stationAccount?.username {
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
                        NoticeBanner(tone: .info, message: StationMessages.main("subsonic.passwordShownOnceHint"))
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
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

            if let errorMessage {
                Section {
                    NoticeBanner(tone: .danger, message: errorMessage)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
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
        guard let station = connection else { return }
        loading = true
        defer { loading = false }
        do {
            try await stationSettings.refreshSubsonic(using: model.client, station: station)
            errorMessage = nil
        } catch {
            Log.network.error("Subsonic status load failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    private func rotatePassword() async {
        guard let station = connection else { return }
        copiedFlag = false
        do {
            try await stationSettings.rotateSubsonic(using: model.client, station: station)
            generatedPassword = stationSettings.subsonicStatus?.password
            errorMessage = nil
        } catch {
            Log.network.error("Subsonic password rotation failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    private func revokePassword() async {
        guard let station = connection else { return }
        generatedPassword = nil
        do {
            try await stationSettings.revokeSubsonic(using: model.client, station: station)
            errorMessage = nil
        } catch {
            Log.network.error("Subsonic password revocation failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }
}
