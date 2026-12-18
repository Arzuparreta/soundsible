import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct LibraryScreen: View {
    enum TopSegment: String, CaseIterable, Identifiable {
        case overview = "overview"
        case songs = "all-tracks"
        case albums = "albums"
        case artists = "artists"
        case playlists = "playlists"
        case favourites = "favourites"
        case saved = "bookmarks"
        case offline = "offline"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .overview: StationMessages.shell("nav.library")
            case .songs: StationMessages.main("library.songs")
            case .albums: StationMessages.main("library.albums")
            case .artists: StationMessages.main("library.artists")
            case .playlists: StationMessages.main("library.playlists")
            case .favourites: StationMessages.shell("nav.favourites")
            case .saved: StationMessages.main("savedEntities.title")
            case .offline: StationMessages.main("library.filterDownloaded")
            }
        }
    }

    let sectionID: String?
    let title: String

    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @Environment(OfflineStore.self) private var offline
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss

    @AppStorage("library:segment") private var selectedSegment = TopSegment.overview
    @AppStorage("library:sort") private var songsSort = LibrarySongsPolicy.Sort.recent
    @AppStorage("library:filter") private var songsFilter = "all"
    @AppStorage("library:albumSort") private var albumsSort = AlbumBrowsePolicy.defaultSort
    @AppStorage("library:albumFilter") private var albumsFilter = ""

    private struct PlaylistEditTarget: Identifiable {
        let playlist: SyncPlaylist
        var id: String { playlist.ref }
    }

    @State private var filterText = ""
    @State private var interactions = PageInteractionController()
    @State private var editingPlaylist: PlaylistEditTarget?
    @State private var reorderingPlaylists = false
    private let design = DesignAppearance()

    private var activeID: String? {
        if let sectionID { return sectionID }
        return selectedSegment == .overview ? nil : selectedSegment.rawValue
    }

    private var playlist: SyncPlaylist? {
        activeID.flatMap { model.collection?.playlist(ref: $0) }
    }

    private var isSongs: Bool { activeID == "all-tracks" }
    private var isAlbums: Bool { activeID == "albums" }
    private var hasAlbumBrowseMetadata: Bool { model.collection?.hasAlbumBrowseMetadata == true }

    private var activeAlbumFilter: AlbumBrowsePolicy.Filter {
        hasAlbumBrowseMetadata ? AlbumBrowsePolicy.Filter(stored: albumsFilter) : .none
    }

    private var items: [PlayableItem] {
        guard let id = activeID else {
            return model.collection?.items(for: nil).items ?? []
        }
        if id == "offline" {
            let syncedSongs = model.collection?.items(for: "all-tracks").items ?? []
            return syncedSongs.filter { offline.isAvailableOffline($0) }
        }
        return model.collection?.items(for: id).items ?? []
    }

    private var displayedItems: [PlayableItem] {
        if isAlbums {
            return model.collection?.libraryAlbums(sort: albumsSort, filter: activeAlbumFilter, locale: locale) ?? items
        }
        if isSongs {
            return model.collection?.librarySongs(sort: songsSort, filter: songsFilter, locale: locale) ?? items
        }
        return items
    }

    private var filter: BrowseCollectionFilter? {
        BrowseCollectionFilter(destination: activeID)
    }

    private var playableItems: [PlayableItem] {
        displayedItems.filter(\.isPlayable)
    }

    var body: some View {
        let source = displayedItems
        let rows = BrowseCollectionFilter.rows(source, filter: filter, text: filterText)
        let playbackList = rows.map(\.item)

        VStack(spacing: 0) {
            if sectionID == nil {
                segmentStrip
                    .padding(.vertical, 8)
                    .background(.bar)
            }

            List {
                if model.stationSession?.requiresUpdate == true || model.collectionFailure != nil {
                    Section {
                        StationUpdateBanner()
                        if let msg = model.collectionFailure {
                            FormNoticeBanner(tone: .warning, message: msg)
                        }
                    }
                }

                if let playlist, let artwork = model.collection?.playlistArtwork(playlist) {
                    Section {
                        HStack {
                            Spacer()
                            MediaArtwork(path: artwork, tier: .hero, seed: playlist.name)
                                .frame(width: 148, height: 148)
                                .clipShape(.rect(cornerRadius: DesignTokens.radiusMd))
                                .overlay {
                                    RoundedRectangle(cornerRadius: DesignTokens.radiusMd)
                                        .stroke(design.palette.hairlineSoft.swiftUIColor, lineWidth: 1)
                                }
                            Spacer()
                        }
                        .listRowBackground(Color.clear)
                    }
                }

                if activeID != nil && playbackList.contains(where: \.isPlayable) {
                    Section {
                        CollectionPlaybackActionBar(
                            items: playbackList,
                            title: resolvedTitle,
                            showsShuffle: isSongs || playlist != nil || activeID == "favourites",
                            showsDj: activeID != "station-podcasts",
                            djButtonTitle: StationMessages.native("nav.dj"),
                            playOverride: activeID == "radio" ? { tracks, idx, _ in
                                try await player.startRadio(from: tracks[idx])
                            } : nil,
                            onError: { interactions.actionFailure = $0 }
                        )
                        .listRowInsets(EdgeInsets(top: 6, leading: design.density.gutter, bottom: 6, trailing: design.density.gutter))
                    }
                }

                if isAlbums, let label = activeAlbumFilter.label {
                    Button {
                        albumsFilter = AlbumBrowsePolicy.Filter.none.stored
                    } label: {
                        Label(label, systemImage: "xmark.circle")
                    }
                }

                if rows.isEmpty {
                    Section {
                        emptyView
                    }
                } else {
                    Section {
                        ForEach(rows) { row in
                            rowView(for: row.item, at: row.playbackIndex, list: playbackList)
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
        .navigationTitle(resolvedTitle)
        .navigationBarTitleDisplayMode(sectionID == nil ? .large : .inline)
        .toolbar { toolbarContent }
        .pageInteractions(interactions)
        .sheet(item: $editingPlaylist) { target in
            PlaylistTracksEditorSheet(playlist: target.playlist, controls: interactions.collectionControls)
        }
        .sheet(isPresented: $reorderingPlaylists) {
            PlaylistOrderEditorSheet(controls: interactions.collectionControls)
        }
        .refreshable {
            await model.refreshCollection()
        }
        .searchable(
            text: $filterText,
            prompt: Text(filter != nil ? StationMessages.main("library.filterCollection") : StationMessages.native("nav.search"))
        )
    }

    private var resolvedTitle: String {
        if let sectionID {
            if let playlist { return playlist.name }
            return model.collection?.items(for: sectionID).title ?? title
        }
        return selectedSegment.title
    }

    private var segmentStrip: some View {
        ScrollableChipBar {
            ForEach(TopSegment.allCases) { segment in
                Chip(segment.title, isSelected: selectedSegment == segment, showCheckmark: false) {
                    selectedSegment = segment
                }
            }
        }
    }

    @ViewBuilder
    private var emptyView: some View {
        if activeID == "bookmarks" {
            ContentUnavailableView(
                StationMessages.main("savedEntities.title"),
                systemImage: "bookmark",
                description: Text(StationMessages.main("savedEntities.empty"))
            )
        } else if activeID == "playlists" {
            ContentUnavailableView(StationMessages.main("playlists.empty"), systemImage: "music.note.list")
        } else if activeID?.hasPrefix("playlist:") == true {
            ContentUnavailableView(StationMessages.main("playlistDetail.empty"), systemImage: "music.note.list")
        } else if activeID == "offline" {
            ContentUnavailableView(StationMessages.main("library.filterDownloaded"), systemImage: "arrow.down.circle")
        } else if !filterText.isEmpty || (isAlbums && activeAlbumFilter != .none) {
            ContentUnavailableView(StationMessages.main("library.noCollectionMatches"), systemImage: "magnifyingglass")
        } else {
            ContentUnavailableView(StationMessages.shell("nav.library"), systemImage: "music.note.list")
        }
    }

    @ViewBuilder
    private func rowView(for item: PlayableItem, at playbackIdx: Int, list: [PlayableItem]) -> some View {
        if item.isBrowsable {
            NavigationLink(value: destination(for: item)) {
                ArtworkMediaRow(
                    title: browsableTitle(item),
                    subtitle: item.subtitle,
                    artwork: item.artworkURL,
                    isRound: activeID == "artists",
                    duration: item.durationSec
                )
            }
            .contextMenu {
                if activeID == "bookmarks" {
                    CollectionActionButtons(ref: item.id, title: item.title, actions: [], controls: interactions.collectionControls)
                } else if activeID == "playlists", let list = model.collection?.playlist(ref: item.id) {
                    playlistMenu(list)
                }
            }
        } else {
            SongRowView(
                item: item,
                isPlaying: player.isCurrent(item),
                isDownloaded: offline.isAvailableOffline(item),
                onTap: {
                    model.haptics.selection()
                    play(list, startingAt: playbackIdx)
                }
            ) {
                songMenu(for: item)
            }
            .disabled(!item.isPlayable || (activeID == "radio" && !model.capabilities.contains(.radio)))
        }
    }

    private func destination(for item: PlayableItem) -> AppDestination {
        if item.id.hasPrefix("show:") || activeID == "bookmarks" {
            return .entity(item.id, title: item.title)
        }
        if item.id.hasPrefix("playlist:") {
            return .playlist(item.id, title: item.title)
        }
        return .librarySection(id: item.id, title: browsableTitle(item))
    }

    @ViewBuilder
    private func songMenu(for item: PlayableItem) -> some View {
        if item.isPlayable && activeID != "radio" {
            PlaybackRequestActions(item: item, actions: [.playNext, .addToQueue])
            PlayOnDeviceAction(item: item, selection: $interactions.remotePlaybackSelection)
            DjTrackActions(item: item, onError: { interactions.actionFailure = $0 })
            if let artistRef = model.collection?.artistRef(for: item) {
                NavigationLink(value: AppDestination.entity(artistRef, title: item.artist)) {
                    Label(StationMessages.native("actions.goToArtist"), systemImage: "person.wave.2")
                }
            }
            if let albumRef = model.collection?.albumRef(for: item) {
                NavigationLink(value: AppDestination.entity(albumRef, title: item.album)) {
                    Label(StationMessages.native("actions.openAlbum"), systemImage: "square.stack")
                }
            }
        }
        if activeID != "radio" {
            TrackShareAction(item: item)
        }
        if activeID != "radio", let ref = model.collection?.itemRef(for: item) {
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

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if activeID != "overview" {
            ToolbarItemGroup(placement: .topBarTrailing) {
                trailingToolbarItems
            }
        }
    }

    @ViewBuilder
    private var trailingToolbarItems: some View {
        if activeID == "all-tracks" {
            songsMenu
        } else if activeID == "albums" {
            albumsMenu
        } else if activeID == "playlists" {
            playlistsToolbarItems
        } else if let playlist {
            playlistDetailToolbarMenu(playlist)
        } else if activeID != nil {
            Menu { offlineActions } label: {
                Label(StationMessages.shell("common.more"), systemImage: "ellipsis.circle")
            }
        }
    }

    @ViewBuilder
    private var playlistsToolbarItems: some View {
        if model.canReorderPlaylists, (model.collection?.playlists.count ?? 0) > 1 {
            Button {
                reorderingPlaylists = true
            } label: {
                Label(StationMessages.main("musicExplorer.edit"), systemImage: "arrow.up.arrow.down")
            }
        }
        if model.canEditPlaylists {
            Button {
                interactions.collectionControls.sheet = .createPlaylist
            } label: {
                Label(StationMessages.main("playlists.new"), systemImage: "plus")
            }
        }
    }

    private func playlistDetailToolbarMenu(_ playlist: SyncPlaylist) -> some View {
        Menu {
            if model.canEditPlaylists {
                Button {
                    editingPlaylist = PlaylistEditTarget(playlist: playlist)
                } label: {
                    Label(StationMessages.main("musicExplorer.edit"), systemImage: "pencil")
                }
            }
            playlistMenu(playlist, dismissOnDelete: true)
            offlineActions
        } label: {
            Label(StationMessages.main("playlistDetail.ariaOptions"), systemImage: "ellipsis.circle")
        }
    }

    private var songsMenu: some View {
        Menu {
            Picker(StationMessages.main("library.sortTitle"), selection: $songsSort) {
                Text(StationMessages.main("library.sortRecent")).tag(LibrarySongsPolicy.Sort.recent)
                Text(StationMessages.main("library.sortAZ")).tag(LibrarySongsPolicy.Sort.az)
                Text(StationMessages.main("library.sortFavFirst")).tag(LibrarySongsPolicy.Sort.fav)
            }
            Section(StationMessages.main("library.filterTitle")) {
                Toggle(
                    StationMessages.main("library.filterDownloaded"),
                    isOn: Binding(
                        get: { songsFilter == LibrarySongsPolicy.downloadedFilter },
                        set: { songsFilter = $0 ? LibrarySongsPolicy.downloadedFilter : "all" }
                    )
                )
            }
            Section { offlineActions }
        } label: {
            Label(StationMessages.main("library.sortTitle"), systemImage: "line.3.horizontal.decrease.circle")
        }
    }

    private var albumsMenu: some View {
        let genres = model.collection?.albumGenres ?? []
        let years = model.collection?.albumYears ?? []
        return Menu {
            Picker(StationMessages.main("library.albumSortTitle"), selection: Binding(
                get: { hasAlbumBrowseMetadata ? albumsSort : SyncCollection.legacyAlbumSort(albumsSort) },
                set: { albumsSort = $0 }
            )) {
                ForEach(
                    hasAlbumBrowseMetadata ? AlbumBrowsePolicy.Sort.allCases : AlbumBrowsePolicy.legacySorts,
                    id: \.self
                ) { sort in
                    Text(StationMessages.main("library.albumSort.\(sort.rawValue)")).tag(sort)
                }
            }
            if hasAlbumBrowseMetadata {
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
            Label(StationMessages.main("library.albumSortTitle"), systemImage: "line.3.horizontal.decrease.circle")
        }
    }

    private func albumFilterButton(_ label: String, filter: AlbumBrowsePolicy.Filter) -> some View {
        Button {
            albumsFilter = filter.stored
        } label: {
            if activeAlbumFilter == filter {
                Label(label, systemImage: "checkmark")
            } else {
                Text(label)
            }
        }
    }

    @ViewBuilder
    private var offlineActions: some View {
        if let activeID, offline.isDownloading(activeID) {
            Text(StationMessages.main("downloads.phaseDownloading"))
        } else if !playableItems.isEmpty, let activeID {
            Button {
                guard let connection = model.pairedConnection else { return }
                offline.pin(collectionID: activeID, items: playableItems, connection: connection)
            } label: {
                Label(StationMessages.native("offline.saveCollection"), systemImage: "arrow.down.circle")
            }
            if playableItems.contains(where: offline.isAvailableOffline) {
                Button(role: .destructive) {
                    offline.unpin(collectionID: activeID)
                } label: {
                    Label(StationMessages.native("offline.removeCollection"), systemImage: "trash")
                }
            }
        }
    }

    @ViewBuilder
    private func playlistMenu(_ playlist: SyncPlaylist, dismissOnDelete: Bool = false) -> some View {
        DuplicatePlaylistButton(ref: playlist.ref, controls: interactions.collectionControls)
        if model.canEditPlaylists, let ids = model.collection?.playlistItemIDs(playlist) {
            if model.capabilities.contains(.playlistArtwork) {
                Button {
                    interactions.collectionControls.sheet = .playlistArtwork(playlist.ref)
                } label: {
                    Label(StationMessages.main("playlistActions.changeCover"), systemImage: "photo")
                }
            }
            Button {
                interactions.collectionControls.sheet = .renamePlaylist(playlist, expectedIDs: ids)
            } label: {
                Label(StationMessages.main("playlistActions.renameTitle"), systemImage: "pencil")
            }
            Button(role: .destructive) {
                interactions.collectionControls.confirmation = CollectionControls.Confirmation(
                    title: StationMessages.main("playlistActions.deleteList"),
                    message: StationMessages.main("playlistActions.deleteMsg", params: ["name": playlist.name]),
                    button: StationMessages.main("playlistActions.deleteConfirm")
                ) {
                    Task {
                        await interactions.collectionControls.perform(
                            .deletePlaylist,
                            CommandRequest(ref: playlist.ref, expectedTrackIds: ids),
                            on: model,
                            completion: { if dismissOnDelete { dismiss() } }
                        )
                    }
                }
            } label: {
                Label(StationMessages.main("playlistActions.deleteList"), systemImage: "trash")
            }
        }
    }

    private func play(_ items: [PlayableItem], startingAt idx: Int, shuffled: Bool = false) {
        Task {
            do {
                guard items.indices.contains(idx) else { return }
                if activeID == "radio" {
                    try await player.startRadio(from: items[idx])
                } else {
                    try await player.playCollection(items, startingAt: idx, title: resolvedTitle, shuffled: shuffled)
                }
            } catch {
                interactions.actionFailure = error.localizedDescription
            }
        }
    }

    private func browsableTitle(_ item: PlayableItem) -> String {
        switch item.id {
        case "all-tracks": StationMessages.main("library.songs")
        case "bookmarks": StationMessages.main("savedEntities.title")
        case "albums": StationMessages.main("library.albums")
        case "artists": StationMessages.main("library.artists")
        case "playlists": StationMessages.main("library.playlists")
        default: item.title
        }
    }
}
