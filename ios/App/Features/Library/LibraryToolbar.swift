import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// What the navigation bar offers for the collection on screen: sort and
/// filter for songs and albums, edit and create for playlists, offline copies
/// for the rest.
struct LibraryToolbarItems: View {
    @Bindable var model: LibraryModel
    let controls: CollectionControls
    let onEditPlaylist: (SyncPlaylist) -> Void
    let onReorderPlaylists: () -> Void
    let onDeleted: () -> Void

    private let design = DesignAppearance()

    var body: some View {
        if model.isSongs {
            songsMenu
        } else if model.isAlbums {
            albumsMenu
        } else if model.activeID == CollectionSection.playlists.rawValue {
            playlistsItems
        } else if let playlist = model.playlist {
            playlistMenu(playlist)
        } else if model.activeID != nil {
            Menu { LibraryOfflineActions(model: model) } label: { glyph(.more, StationMessages.shell("common.more")) }
        }
    }

    private func glyph(_ icon: SoundsibleIcon, _ label: String) -> some View {
        IconView(icon, size: design.density.iconMd).accessibilityLabel(label)
    }

    @ViewBuilder
    private var playlistsItems: some View {
        if model.canReorderPlaylists {
            Button(action: onReorderPlaylists) {
                glyph(.move, StationMessages.main("musicExplorer.edit"))
            }
        }
        if model.canEditPlaylists {
            Button {
                controls.sheet = .createPlaylist
            } label: {
                glyph(.plus, StationMessages.main("playlists.new"))
            }
        }
    }

    private func playlistMenu(_ playlist: SyncPlaylist) -> some View {
        Menu {
            if model.canEditPlaylists {
                Button {
                    onEditPlaylist(playlist)
                } label: {
                    Label(StationMessages.main("musicExplorer.edit"), systemImage: "pencil")
                }
            }
            LibraryPlaylistMenu(model: model, playlist: playlist, controls: controls, onDeleted: onDeleted)
            LibraryOfflineActions(model: model)
        } label: {
            glyph(.more, StationMessages.main("playlistDetail.ariaOptions"))
        }
    }

    private var songsMenu: some View {
        Menu {
            Picker(StationMessages.main("library.sortTitle"), selection: $model.songsSort) {
                Text(StationMessages.main("library.sortRecent")).tag(LibrarySongsPolicy.Sort.recent)
                Text(StationMessages.main("library.sortAZ")).tag(LibrarySongsPolicy.Sort.az)
                Text(StationMessages.main("library.sortFavFirst")).tag(LibrarySongsPolicy.Sort.fav)
            }
            Section(StationMessages.main("library.filterTitle")) {
                Toggle(StationMessages.main("library.filterDownloaded"), isOn: $model.showsDownloadedSongsOnly)
            }
            Section { LibraryOfflineActions(model: model) }
        } label: {
            glyph(.sort, StationMessages.main("library.sortTitle"))
        }
    }

    private var albumsMenu: some View {
        let genres = model.albumGenres
        let years = model.albumYears
        return Menu {
            Picker(StationMessages.main("library.albumSortTitle"), selection: $model.albumsSort) {
                ForEach(model.availableAlbumSorts, id: \.self) { sort in
                    Text(StationMessages.main("library.albumSort.\(sort.rawValue)")).tag(sort)
                }
            }
            if model.hasAlbumBrowseMetadata {
                Section(StationMessages.main("library.albumFilterTitle")) {
                    albumFilterButton(StationMessages.main("library.albumFilterAll"), filter: .none)
                    Menu(StationMessages.main("library.albumFilterByGenre")) {
                        ForEach(genres, id: \.self) { g in albumFilterButton(g, filter: .genre(g)) }
                    }
                    .disabled(genres.isEmpty)
                    Menu(StationMessages.main("library.albumFilterByYear")) {
                        ForEach(years, id: \.self) { y in albumFilterButton(String(y), filter: .year(y)) }
                    }
                    .disabled(years.isEmpty)
                }
            }
        } label: {
            glyph(.sort, StationMessages.main("library.albumSortTitle"))
        }
    }

    private func albumFilterButton(_ label: String, filter: AlbumBrowsePolicy.Filter) -> some View {
        Button {
            model.activeAlbumFilter = filter
        } label: {
            if model.activeAlbumFilter == filter {
                Label(label, systemImage: "checkmark")
            } else {
                Text(label)
            }
        }
    }
}
