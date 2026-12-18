import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct PlaylistTracksEditorSheet: View {
    struct Entry: Identifiable {
        let id: Int
        let item: PlayableItem?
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
                FormNoticeSection(message: failure)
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
            .playlistEditorChrome(
                title: playlist.name,
                controls: controls,
                canSave: model.collectionStore.canEditPlaylists,
                onSave: save
            )
            .onAppear(perform: loadEntries)
        }
    }

    private func loadEntries() {
        guard let collection = model.collectionStore.collection,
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
                on: model.collectionStore,
                presentsAlert: false,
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
                FormNoticeSection(message: failure)
                ForEach(playlists, id: \.ref) { playlist in
                    ArtworkMediaRow(
                        title: playlist.name,
                        subtitle: "",
                        artwork: model.collectionStore.collection?.playlistArtwork(playlist),
                        artworkSize: 40
                    )
                }
                .onMove { offsets, target in
                    guard !controls.busy else { return }
                    playlists.move(fromOffsets: offsets, toOffset: target)
                }
            }
            .playlistEditorChrome(
                title: StationMessages.main("playlists.title"),
                controls: controls,
                canSave: model.collectionStore.canReorderPlaylists,
                onSave: save
            )
            .onAppear {
                let current = model.collectionStore.collection?.playlists ?? []
                expectedOrder = current
                playlists = current
            }
        }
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
                on: model.collectionStore,
                presentsAlert: false,
                onFailure: { error in failure = error.localizedDescription },
                completion: { dismiss() }
            )
        }
    }
}

private struct PlaylistEditorChromeModifier: ViewModifier {
    let title: String
    let controls: CollectionControls
    let canSave: Bool
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .environment(\.editMode, .constant(.active))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(StationMessages.shell("common.cancel")) { dismiss() }
                        .disabled(controls.busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(StationMessages.shell("common.save"), action: onSave)
                        .disabled(controls.busy || !canSave)
                }
            }
            .overlay(alignment: .bottom) {
                if controls.busy { BusyPillOverlay() }
            }
            .interactiveDismissDisabled(controls.busy)
    }
}

private extension View {
    func playlistEditorChrome(
        title: String,
        controls: CollectionControls,
        canSave: Bool,
        onSave: @escaping () -> Void
    ) -> some View {
        modifier(PlaylistEditorChromeModifier(
            title: title, controls: controls, canSave: canSave, onSave: onSave
        ))
    }
}
