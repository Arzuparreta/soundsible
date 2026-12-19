import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct OfflineStorageSettingsView: View {
    let owner: String

    var body: some View {
        ScreenHost(make: { [owner] in OfflineStorageModel(owner: owner) }) {
            OfflineStorageContent(screen: $0, owner: owner)
        }
    }
}

private struct OfflineStorageContent: View {
    @Environment(AppModel.self) private var app

    let screen: OfflineStorageModel
    let owner: String
    @State private var confirmRemoveAll = false

    private var offline: OfflineStore { app.offline }

    var body: some View {
        List {
            if offline.owner == owner {
                storageSection
                copiesSection
            }
        }
        .settingsScreen(StationMessages.native("offline.title"))
        .task { screen.bind(app) }
        .confirmationDialog(StationMessages.native("offline.removeAllConfirm"), isPresented: $confirmRemoveAll) {
            Button(StationMessages.native("offline.removeAll"), role: .destructive) {
                screen.removeAll()
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        } message: {
            Text(StationMessages.native("offline.removeAllNote"))
        }
        .alert(StationMessages.native("offline.removeFailed"), isPresented: Binding(
            get: { offline.owner == owner && offline.removalFailed },
            set: { if !$0 { offline.acknowledgeRemovalFailure() } }
        )) {
            Button(StationMessages.native("common.ok")) { offline.acknowledgeRemovalFailure() }
        }
    }

    private var storageSection: some View {
        SettingsSection(StationMessages.native("offline.storageUsed"), footer: StationMessages.native("offline.storageNote")) {
            SettingsValueRow(StationMessages.native("offline.storageUsed"), value: AppFormatters.bytes(offline.usedBytes))
            Picker(StationMessages.native("offline.limit"), selection: Binding(
                get: { screen.budget },
                set: { screen.budget = $0 }
            )) {
                Text(StationMessages.native("offline.noLimit")).tag(Int64(0))
                Text("1 GB").tag(Int64(1_000_000_000))
                Text("4 GB").tag(Int64(4_000_000_000))
                Text("16 GB").tag(Int64(16_000_000_000))
            }
            .settingsRowChrome()
            SettingsActionRow(StationMessages.native("offline.clearCache")) {
                screen.clearArtworkCache()
            }
            if screen.artworkCleared {
                SettingsCaptionRow(StationMessages.native("common.done"))
            }
            SettingsActionRow(StationMessages.native("offline.removeAll"), role: .destructive) {
                confirmRemoveAll = true
            }
        }
    }

    @ViewBuilder
    private var copiesSection: some View {
        let transfers = offline.transferRows.sorted { $0.id < $1.id }
        let active = transfers.filter { $0.download.failed != true }
        let failed = transfers.filter { $0.download.failed == true }
        let ready = offline.library.tracks.values.sorted { $0.downloadedAt > $1.downloadedAt }
        if active.isEmpty && failed.isEmpty && ready.isEmpty {
            SettingsSection { SettingsCaptionRow(StationMessages.native("offline.empty")) }
        }
        if !active.isEmpty {
            SettingsSection(StationMessages.native("offline.inProgress")) {
                ForEach(active) { row in transferRow(row) }
            }
        }
        if !failed.isEmpty {
            SettingsSection(StationMessages.native("offline.failed")) {
                ForEach(failed) { row in transferRow(row) }
            }
        }
        if !ready.isEmpty {
            SettingsSection(StationMessages.native("offline.ready")) {
                ForEach(ready, id: \.trackID) { track in
                    VStack(alignment: .leading, spacing: 6) {
                        identity(title: track.title, artist: track.artist, trackID: track.trackID)
                        Text(AppFormatters.bytes(track.byteSize)).themedFont(.label, ink: .secondary)
                        removeButton(StationMessages.native("offline.remove"), owners: track.pinnedBy) {
                            screen.removeTrack(track)
                        }
                    }
                    .settingsRowChrome()
                }
            }
        }
    }

    private func transferRow(_ row: OfflineStore.TransferRow) -> some View {
        let transfer = row.download
        return VStack(alignment: .leading, spacing: 6) {
            identity(title: transfer.title, artist: transfer.artist, trackID: transfer.trackID)
            if transfer.failed == true {
                if transfer.mediaPath != nil, app.session.pairedConnection != nil {
                    Button(StationMessages.shell("common.retry")) {
                        screen.retry(row.id)
                    }
                    .themedFont(.label, ink: .accent)
                    .buttonStyle(.borderless)
                } else {
                    Text(StationMessages.native("offline.retryPrompt")).themedFont(.label, ink: .secondary)
                }
                removeButton(StationMessages.native("offline.remove"), owners: transfer.collections) {
                    screen.removeTransfer(row.id)
                }
            } else {
                if let progress = row.progress {
                    ProgressView(StationMessages.native("offline.downloading"), value: progress)
                } else {
                    ProgressView(StationMessages.native("offline.preparing"))
                }
                removeButton(StationMessages.native("offline.cancel"), owners: transfer.collections) {
                    screen.removeTransfer(row.id)
                }
            }
        }
        .settingsRowChrome()
    }

    private func identity(title: String?, artist: String?, trackID: String) -> some View {
        let song = title == nil ? app.collectionStore.collection?.song(sourceID: trackID) : nil
        let displayTitle = title ?? song?.title
        let details = displayTitle == nil ? trackID : (artist ?? song?.artist)
        return VStack(alignment: .leading) {
            Text(displayTitle ?? StationMessages.main("downloads.fallbackTitle")).themedFont(.title, weight: .medium)
            if let details, !details.isEmpty {
                Text(details).themedFont(.label, ink: .secondary)
            }
        }
    }

    @ViewBuilder
    private func removeButton(_ title: String, owners: Set<String>, action: @escaping () -> Void) -> some View {
        if OfflineTransfer.permitsIndividualRemoval(owners: owners) {
            Button(title, role: .destructive, action: action)
                .themedFont(.label, ink: .danger)
                .buttonStyle(.borderless)
        } else {
            Text(StationMessages.native("offline.multiCollection")).themedFont(.label, ink: .secondary)
        }
    }
}
