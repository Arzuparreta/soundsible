import SoundsibleContract
import SoundsibleCore
import SwiftUI

struct PlaylistArtworkSheet: View {
    let ref: Ref
    let controls: CollectionControls

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                if let collection = model.collection, let playlist = collection.playlist(ref: ref),
                   let ids = collection.playlistItemIDs(playlist) {
                    let current = collection.customPlaylistArtworkID(playlist)
                    let items = collection.items(for: ref).items
                    Button { save("", ids: ids) } label: {
                        HStack {
                            Label(collectionText("coverPicker.none"), systemImage: "sparkles")
                            Spacer()
                            selectionMark(current == nil)
                        }
                    }
                    .accessibilityAddTraits(current == nil ? .isSelected : [])
                    .disabled(controls.busy || current == nil || !model.canEditPlaylists)

                    if items.isEmpty {
                        Text(collectionText("coverPicker.empty")).foregroundStyle(.secondary)
                    }
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        if let id = item.itemID {
                            Button { save(id, ids: ids) } label: {
                                HStack {
                                    ArtworkMediaRow(
                                        title: item.title, subtitle: item.subtitle, artwork: item.artworkURL,
                                        duration: nil, isDownloaded: false
                                    )
                                    selectionMark(current == id)
                                }
                            }
                            .accessibilityAddTraits(current == id ? .isSelected : [])
                            .disabled(controls.busy || current == id || !model.canEditPlaylists)
                        }
                    }
                } else {
                    Text(StationMessages.shell("common.loadFailed")).foregroundStyle(.secondary)
                }
                if controls.busy {
                    ProgressView()
                }
                if let failure {
                    Text(failure).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(StationMessages.shell("common.cancel")) { dismiss() }
                        .disabled(controls.busy)
                }
            }
            .interactiveDismissDisabled(controls.busy)
        }
    }

    private var title: String {
        guard let playlist = model.collection?.playlist(ref: ref) else {
            return collectionText("playlistActions.changeCover")
        }
        return collectionText("coverPicker.header", ["name": playlist.name])
    }

    @ViewBuilder
    private func selectionMark(_ selected: Bool) -> some View {
        if selected {
            Image(systemName: "checkmark").foregroundStyle(Color.accentColor).accessibilityHidden(true)
        }
    }

    private func save(_ choice: String, ids: [String]) {
        guard !controls.busy, model.capabilities.contains(.playlistArtwork) else { return }
        failure = nil
        controls.busy = true
        Task {
            defer { controls.busy = false }
            do {
                try await controls.run(
                    .updatePlaylist, CommandRequest(ref: ref, expectedTrackIds: ids, coverTrackId: choice), on: model
                )
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
