import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct PlaylistTracksEditorSheet: View {
    struct Entry: Identifiable {
        let id: Int
        let item: CarItem?
        let itemID: String
    }

    let playlist: SyncPlaylist
    let controls: CollectionControls

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [Entry] = []
    @State private var expectedIDs: [String] = []
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                if let failure {
                    Section {
                        NoticeBanner(tone: .danger, message: failure)
                    }
                }
                ForEach(entries) { entry in
                    if let item = entry.item {
                        ArtworkMediaRow(
                            title: item.title,
                            subtitle: item.subtitle,
                            artwork: item.artworkURL,
                            duration: item.durationSec,
                            isDownloaded: false
                        )
                    } else {
                        Text(entry.itemID)
                            .foregroundStyle(.secondary)
                    }
                }
                .onMove { offsets, target in
                    guard !controls.busy else { return }
                    entries.move(fromOffsets: offsets, toOffset: target)
                }
                .onDelete { offsets in
                    guard !controls.busy else { return }
                    let removable = IndexSet(offsets.filter { entries[$0].item != nil })
                    entries.remove(atOffsets: removable)
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(playlist.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(StationMessages.shell("common.cancel")) { dismiss() }
                        .disabled(controls.busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(StationMessages.shell("common.save"), action: save)
                        .disabled(controls.busy || !model.canEditPlaylists)
                }
            }
            .onAppear(perform: loadEntries)
        }
        .interactiveDismissDisabled(controls.busy)
    }

    private func loadEntries() {
        guard let collection = model.collection,
              let ids = collection.playlistItemIDs(playlist) else { return }
        expectedIDs = ids
        let rows = collection.items(for: playlist.ref).items
        let byID = Dictionary(rows.compactMap { row in row.itemID.map { ($0, row) } }, uniquingKeysWith: { first, _ in first })
        entries = ids.enumerated().map { idx, id in
            Entry(id: idx, item: byID[id], itemID: id)
        }
    }

    private func save() {
        let nextIDs = entries.map(\.itemID)
        guard nextIDs != expectedIDs else {
            dismiss()
            return
        }
        failure = nil
        Task {
            await controls.perform(
                .updatePlaylist,
                CommandRequest(ref: playlist.ref, expectedTrackIds: expectedIDs, trackIds: nextIDs),
                on: model,
                onFailure: { error in failure = error.localizedDescription },
                completion: { dismiss() }
            )
        }
    }
}

struct PlaylistOrderEditorSheet: View {
    let controls: CollectionControls

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var expectedOrder: [SyncPlaylist] = []
    @State private var playlists: [SyncPlaylist] = []
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                if let failure {
                    Section {
                        NoticeBanner(tone: .danger, message: failure)
                    }
                }
                ForEach(playlists, id: \.ref) { playlist in
                    HStack(spacing: 12) {
                        MediaArtwork(path: model.collection?.playlistArtwork(playlist), tier: .thumbnail, seed: playlist.name)
                            .frame(width: 40, height: 40)
                            .clipShape(.rect(cornerRadius: DesignTokens.radiusSm))
                        Text(playlist.name)
                    }
                }
                .onMove { offsets, target in
                    guard !controls.busy else { return }
                    playlists.move(fromOffsets: offsets, toOffset: target)
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(StationMessages.main("playlists.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(StationMessages.shell("common.cancel")) { dismiss() }
                        .disabled(controls.busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(StationMessages.shell("common.save"), action: save)
                        .disabled(controls.busy || !model.canReorderPlaylists)
                }
            }
            .onAppear {
                let current = model.collection?.playlists ?? []
                expectedOrder = current
                playlists = current
            }
        }
        .interactiveDismissDisabled(controls.busy)
    }

    private func save() {
        guard playlists.map(\.ref) != expectedOrder.map(\.ref) else {
            dismiss()
            return
        }
        failure = nil
        Task {
            await controls.perform(
                .reorderPlaylists,
                CommandRequest(
                    ref: "station:collection",
                    expectedOrder: expectedOrder.map(\.name),
                    order: playlists.map(\.name)
                ),
                on: model,
                onFailure: { error in failure = error.localizedDescription },
                completion: { dismiss() }
            )
        }
    }
}
