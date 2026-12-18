import SoundsibleCore
import SwiftUI

struct OfflineStorageSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(OfflineStore.self) private var offline

    @State private var confirmRemoveAll = false
    @State private var artworkCleared = false

    let owner: String

    var body: some View {
        Form {
            if offline.owner == owner {
                storageSection
                copiesSection
            }
        }
        .navigationTitle(StationMessages.native("offline.title"))
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(StationMessages.native("offline.removeAllConfirm"), isPresented: $confirmRemoveAll) {
            Button(StationMessages.native("offline.removeAll"), role: .destructive) {
                guard offline.owner == owner else { return }
                offline.removeEverything()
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
        Section {
            LabeledContent(
                StationMessages.native("offline.storageUsed"),
                value: AppFormatters.bytes(offline.usedBytes)
            )
            Picker(StationMessages.native("offline.limit"), selection: Binding(
                get: { offline.byteBudget ?? 0 },
                set: { if offline.owner == owner { offline.byteBudget = $0 == 0 ? nil : $0 } }
            )) {
                Text(StationMessages.native("offline.noLimit")).tag(Int64(0))
                Text("1 GB").tag(Int64(1_000_000_000))
                Text("4 GB").tag(Int64(4_000_000_000))
                Text("16 GB").tag(Int64(16_000_000_000))
            }
            Button(StationMessages.native("offline.clearCache")) {
                model.artworkService?.invalidateAll()
                artworkCleared = true
            }
            if artworkCleared {
                Text(StationMessages.native("common.done"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button(StationMessages.native("offline.removeAll"), role: .destructive) {
                confirmRemoveAll = true
            }
        } header: {
            Text(StationMessages.native("offline.storageUsed"))
        } footer: {
            Text(StationMessages.native("offline.storageNote"))
        }
    }

    @ViewBuilder
    private var copiesSection: some View {
        let transfers = offline.transferRows.sorted { $0.id < $1.id }
        let active = transfers.filter { $0.download.failed != true }
        let failed = transfers.filter { $0.download.failed == true }
        let ready = offline.library.tracks.values.sorted { $0.downloadedAt > $1.downloadedAt }
        if active.isEmpty && failed.isEmpty && ready.isEmpty {
            Section {
                Text(StationMessages.native("offline.empty"))
                    .foregroundStyle(.secondary)
            }
        }
        if !active.isEmpty {
            Section(StationMessages.native("offline.inProgress")) {
                ForEach(active) { row in transferRow(row) }
            }
        }
        if !failed.isEmpty {
            Section(StationMessages.native("offline.failed")) {
                ForEach(failed) { row in transferRow(row) }
            }
        }
        if !ready.isEmpty {
            Section(StationMessages.native("offline.ready")) {
                ForEach(ready, id: \.trackID) { track in
                    VStack(alignment: .leading, spacing: 6) {
                        identity(title: track.title, artist: track.artist, trackID: track.trackID)
                        Text(AppFormatters.bytes(track.byteSize))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        removeButton(StationMessages.native("offline.remove"), owners: track.pinnedBy) {
                            offline.removeTrack(track, owner: owner)
                        }
                    }
                }
            }
        }
    }

    private func transferRow(_ row: OfflineStore.TransferRow) -> some View {
        let transfer = row.download
        return VStack(alignment: .leading, spacing: 6) {
            identity(title: transfer.title, artist: transfer.artist, trackID: transfer.trackID)
            if transfer.failed == true {
                if transfer.mediaPath != nil, let connection = model.session.pairedConnection {
                    Button(StationMessages.shell("common.retry")) {
                        offline.retry(row.id, connection: connection)
                    }
                    .buttonStyle(.borderless)
                } else {
                    Text(StationMessages.native("offline.retryPrompt"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                removeButton(StationMessages.native("offline.remove"), owners: transfer.collections) {
                    offline.removeTransfer(row.id, owner: owner)
                }
            } else {
                if let progress = row.progress {
                    ProgressView(StationMessages.native("offline.downloading"), value: progress)
                } else {
                    ProgressView(StationMessages.native("offline.preparing"))
                }
                removeButton(StationMessages.native("offline.cancel"), owners: transfer.collections) {
                    offline.removeTransfer(row.id, owner: owner)
                }
            }
        }
    }

    private func identity(title: String?, artist: String?, trackID: String) -> some View {
        let song = title == nil ? model.collectionStore.collection?.song(sourceID: trackID) : nil
        let displayTitle = title ?? song?.title
        let details = displayTitle == nil ? trackID : (artist ?? song?.artist)
        return VStack(alignment: .leading) {
            Text(displayTitle ?? StationMessages.main("downloads.fallbackTitle"))
            if let details, !details.isEmpty {
                Text(details)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func removeButton(
        _ title: String,
        owners: Set<String>,
        action: @escaping () -> Void
    ) -> some View {
        if OfflineTransfer.permitsIndividualRemoval(owners: owners) {
            Button(title, role: .destructive, action: action)
                .buttonStyle(.borderless)
        } else {
            Text(StationMessages.native("offline.multiCollection"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}
