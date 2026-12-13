import SoundsibleCore
import SwiftUI

struct OfflineManagerView: View {
    @Environment(AppModel.self) private var model
    @Environment(OfflineStore.self) private var offline
    @State private var confirmRemoveAll = false
    let owner: String

    var body: some View {
        Form {
            if offline.owner == owner {
                storage
                copies
            }
        }
        .navigationTitle("Offline downloads")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Remove all offline downloads?", isPresented: $confirmRemoveAll) {
            Button("Remove all downloads", role: .destructive) {
                guard offline.owner == owner else { return }
                offline.removeEverything()
            }
        } message: {
            Text("This also cancels transfers in progress.")
        }
        .alert("Could not remove offline downloads", isPresented: Binding(
            get: { offline.owner == owner && offline.removalFailed },
            set: { if !$0 { offline.acknowledgeRemovalFailure() } }
        )) {
            Button("OK") { offline.acknowledgeRemovalFailure() }
        }
    }

    private var storage: some View {
        Section {
            LabeledContent("Downloaded", value: SettingsView.bytes(offline.usedBytes))
            Picker("Storage limit", selection: Binding(
                get: { offline.byteBudget ?? 0 },
                set: { if offline.owner == owner { offline.byteBudget = $0 == 0 ? nil : $0 } }
            )) {
                Text("No limit").tag(Int64(0))
                Text("1 GB").tag(Int64(1_000_000_000))
                Text("4 GB").tag(Int64(4_000_000_000))
                Text("16 GB").tag(Int64(16_000_000_000))
            }
            Button("Remove all downloads", role: .destructive) { confirmRemoveAll = true }
        } header: {
            Text("Storage")
        } footer: {
            Text("The storage limit applies to copies without collection pins.")
        }
    }

    @ViewBuilder private var copies: some View {
        let transfers = offline.transferRows.sorted { $0.id < $1.id }
        let active = transfers.filter { $0.download.failed != true }
        let failed = transfers.filter { $0.download.failed == true }
        let ready = offline.library.tracks.values.sorted { $0.downloadedAt > $1.downloadedAt }
        if active.isEmpty && failed.isEmpty && ready.isEmpty {
            Section {
                Text("No offline downloads")
                    .foregroundStyle(.secondary)
            }
        }
        if !active.isEmpty {
            Section("In progress") {
                ForEach(active) { row in transferRow(row) }
            }
        }
        if !failed.isEmpty {
            Section("Failed") {
                ForEach(failed) { row in transferRow(row) }
            }
        }
        if !ready.isEmpty {
            Section("Available offline") {
                ForEach(ready, id: \.trackID) { track in
                    VStack(alignment: .leading, spacing: 6) {
                        identity(title: track.title, artist: track.artist, trackID: track.trackID)
                        Text(SettingsView.bytes(track.byteSize))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        removeButton("Remove", owners: track.pinnedBy) {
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
                if transfer.mediaPath != nil, case let .paired(connection) = model.phase {
                    Button("Retry") { offline.retry(row.id, connection: connection) }
                        .buttonStyle(.borderless)
                } else {
                    Text("To retry, make the collection available offline again.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                removeButton("Remove", owners: transfer.collections) {
                    offline.removeTransfer(row.id, owner: owner)
                }
            } else {
                if let progress = row.progress {
                    ProgressView("Downloading", value: progress)
                } else {
                    ProgressView("Preparing download")
                }
                removeButton("Cancel download", owners: transfer.collections) {
                    offline.removeTransfer(row.id, owner: owner)
                }
            }
        }
    }

    private func identity(title: String?, artist: String?, trackID: String) -> some View {
        let song = title == nil ? model.collection?.song(sourceID: trackID) : nil
        let displayTitle = title ?? song?.title
        let details = displayTitle == nil ? trackID : (artist ?? song?.artist)
        return VStack(alignment: .leading) {
            Text(displayTitle ?? String(localized: "Unknown track"))
            if let details, !details.isEmpty {
                Text(details)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func removeButton(
        _ title: LocalizedStringKey, owners: Set<String>, action: @escaping () -> Void
    ) -> some View {
        if OfflineTransfer.permitsIndividualRemoval(owners: owners) {
            Button(title, role: .destructive, action: action)
                .buttonStyle(.borderless)
        } else {
            Text("Requested by multiple collections")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}
