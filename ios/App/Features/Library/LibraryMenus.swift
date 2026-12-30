import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// The context and overflow menu of a song row.
struct LibrarySongMenu: View {
    let model: LibraryModel
    let item: PlayableItem
    @Bindable var interactions: PageInteractionController
    var onSelect: (() -> Void)? = nil

    var body: some View {
        if let onSelect, model.supportsMultiSelect, item.isPlayable {
            Button(action: onSelect) {
                Label(StationMessages.native("selection.select"), systemImage: "checkmark.circle")
            }
        }
        if item.isPlayable && !model.isRadio {
            PlaybackRequestActions(item: item, actions: [.playNext, .addToQueue])
            TrackOfflineMenuAction(item: item, onError: { interactions.actionFailure = $0 })
            PlayOnDeviceAction(item: item, selection: $interactions.remotePlaybackSelection)
            DjTrackActions(item: item, onError: { interactions.actionFailure = $0 })
            if let artistRef = model.artistRef(for: item) {
                NavigationLink(value: Route.page(artistRef, title: item.artist)) {
                    Label(StationMessages.native("actions.goToArtist"), systemImage: "person.wave.2")
                }
            }
            if let albumRef = model.albumRef(for: item) {
                NavigationLink(value: Route.page(albumRef, title: item.album)) {
                    Label(StationMessages.native("actions.openAlbum"), systemImage: "square.stack")
                }
            }
        }
        if !model.isRadio {
            TrackShareAction(item: item)
        }
        if !model.isRadio, let ref = model.itemRef(for: item) {
            CollectionActionButtons(
                ref: ref,
                title: item.title,
                actions: [],
                controls: interactions.collectionControls,
                keys: item.collectionKeys ?? [],
                metadataRef: item.stationFileRef,
                trackID: item.trackID
            )
        }
    }
}

/// Duplicate, change cover, rename and delete for one playlist.
struct LibraryPlaylistMenu: View {
    let model: LibraryModel
    let playlist: SyncPlaylist
    let controls: CollectionControls
    var onDeleted: (() -> Void)?

    var body: some View {
        DuplicatePlaylistButton(ref: playlist.ref, controls: controls)
        if let ids = model.editablePlaylistItemIDs(playlist) {
            if model.canChangePlaylistArtwork {
                Button {
                    controls.sheet = .playlistArtwork(playlist.ref)
                } label: {
                    Label(StationMessages.main("playlistActions.changeCover"), systemImage: "photo")
                }
            }
            Button {
                controls.sheet = .renamePlaylist(playlist, expectedIDs: ids)
            } label: {
                Label(StationMessages.main("playlistActions.renameTitle"), systemImage: "pencil")
            }
            Button(role: .destructive) {
                controls.confirmation = CollectionControls.Confirmation(
                    title: StationMessages.main("playlistActions.deleteList"),
                    message: StationMessages.main("playlistActions.deleteMsg", params: ["name": playlist.name]),
                    button: StationMessages.main("playlistActions.deleteConfirm")
                ) {
                    Task {
                        await controls.perform(
                            .deletePlaylist,
                            CommandRequest(ref: playlist.ref, expectedTrackIds: ids),
                            on: model.collectionStore,
                            completion: { onDeleted?() }
                        )
                    }
                }
            } label: {
                Label(StationMessages.main("playlistActions.deleteList"), systemImage: "trash")
            }
        }
        if model.playlist == nil {
            if model.isDownloading(playlist: playlist) {
                Button(role: .destructive) {
                    model.cancelOffline(playlist: playlist)
                } label: {
                    Label(StationMessages.native("offline.cancel"), systemImage: "xmark.circle")
                }
            } else {
                if !model.playlistItems(for: playlist).isEmpty {
                    Button {
                        model.saveOffline(playlist: playlist)
                    } label: {
                        Label(StationMessages.native("offline.saveCollection"), systemImage: "arrow.down.circle")
                    }
                }
                if model.hasOfflineCopies(for: playlist) {
                    Button(role: .destructive) {
                        model.removeOffline(playlist: playlist)
                    } label: {
                        Label(StationMessages.native("offline.removeCollection"), systemImage: "trash")
                    }
                }
            }
        }
    }
}

/// Save or remove the offline copy of the collection on screen.
struct LibraryOfflineActions: View {
    let model: LibraryModel
    @Environment(\.locale) private var locale

    var body: some View {
        if model.isDownloadingActive {
            Button(role: .destructive) {
                model.cancelOffline()
            } label: {
                Label(StationMessages.native("offline.cancel"), systemImage: "xmark.circle")
            }
        } else {
            if model.canSaveOffline(locale: locale) {
                Button {
                    model.saveOffline(locale: locale)
                } label: {
                    Label(StationMessages.native("offline.saveCollection"), systemImage: "arrow.down.circle")
                }
            }
            if model.hasOfflineCopies(locale: locale) {
                Button(role: .destructive) {
                    model.removeOffline(locale: locale)
                } label: {
                    Label(StationMessages.native("offline.removeCollection"), systemImage: "trash")
                }
            }
        }
    }
}
