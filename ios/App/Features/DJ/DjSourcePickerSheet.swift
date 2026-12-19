import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct DjSourcePickerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let onSelect: @MainActor ([PlayableItem], String) async -> Void
    @State private var busy = false

    var body: some View {
        NavigationStack {
            List {
                if let playlists = model.collectionStore.collection?.playlists, !playlists.isEmpty {
                    Section(StationMessages.main("library.playlists")) {
                        ForEach(playlists, id: \.ref) { playlist in
                            let tracks = model.collectionStore.collection?.items(for: playlist.ref).items ?? []
                            Button {
                                pick(tracks: tracks, label: playlist.name)
                            } label: {
                                ArtworkMediaRow(
                                    title: playlist.name,
                                    subtitle: "\(tracks.count)",
                                    artwork: model.collectionStore.collection?.playlistArtwork(playlist),
                                    artworkSize: 40
                                )
                            }
                            .disabled(tracks.isEmpty || busy)
                        }
                    }
                }

                if let albums = model.collectionStore.collection?.items(in: .albums).items, !albums.isEmpty {
                    Section(StationMessages.main("library.albums")) {
                        ForEach(albums.prefix(40), id: \.id) { album in
                            let tracks = model.collectionStore.collection?.items(for: album.id).items ?? []
                            Button {
                                pick(tracks: tracks, label: album.title)
                            } label: {
                                ArtworkMediaRow(
                                    title: album.title,
                                    subtitle: album.artist,
                                    artwork: album.artworkURL,
                                    artworkSize: 40
                                )
                            }
                            .disabled(tracks.isEmpty || busy)
                        }
                    }
                }

                if let allSongs = model.collectionStore.collection?.items(in: .allTracks).items, !allSongs.isEmpty {
                    Section(StationMessages.main("library.songs")) {
                        Button(StationMessages.main("library.songs")) {
                            pick(tracks: Array(allSongs.prefix(100)), label: StationMessages.main("library.songs"))
                        }
                        .disabled(busy)
                    }
                }
            }
            .navigationTitle(StationMessages.native("dj.addSource"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(StationMessages.shell("common.cancel")) { dismiss() }
                        .disabled(busy)
                }
            }
        }
    }

    private func pick(tracks: [PlayableItem], label: String) {
        guard !busy else { return }
        busy = true
        Task {
            await onSelect(tracks, label)
            busy = false
            dismiss()
        }
    }
}
