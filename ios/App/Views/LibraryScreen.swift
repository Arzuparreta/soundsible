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
    @State private var collectionControls = CollectionControls()
    @State private var remotePlaybackSelection: PlayOnDeviceSelection?
    @State private var editingPlaylist: PlaylistEditTarget?
    @State private var reorderingPlaylists = false
    @State private var failure: String?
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

    private var items: [CarItem] {
        guard let id = activeID else {
            return model.collection?.items(for: nil).items ?? []
        }
        if id == "offline" {
            let syncedSongs = model.collection?.items(for: "all-tracks").items ?? []
            return syncedSongs.filter { offline.isAvailableOffline($0) }
        }
        return model.collection?.items(for: id).items ?? []
    }

    private var displayedItems: [CarItem] {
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

    private var playableItems: [CarItem] {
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
                if model.stationSession?.requiresUpdate == true || model.collectionFailure != nil || failure != nil {
                    Section {
                        StationUpdateBanner()
                        if let msg = failure ?? model.collectionFailure {
                            NoticeBanner(tone: .warning, message: msg)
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
                            Spacer()
                        }
                        .listRowBackground(Color.clear)
                    }
                }

                if activeID != nil, let firstPlayable = playbackList.firstIndex(where: \.isPlayable) {
                    Section {
                        HStack(spacing: 10) {
                            ActionButton(StationMessages.shell("common.play"), systemImage: "play.fill", tone: .primary) {
                                model.haptics.impact(.light)
                                play(playbackList, startingAt: firstPlayable)
                            }
                            if isSongs || playlist != nil || activeID == "favourites" {
                                ActionButton(StationMessages.shell("nowPlaying.shuffle"), systemImage: "shuffle") {
                                    model.haptics.impact(.light)
                                    let idx = playbackList.indices.filter { playbackList[$0].isPlayable }.randomElement() ?? firstPlayable
                                    play(playbackList, startingAt: idx, shuffled: true)
                                }
                            }
                            if model.canUseDj, activeID != "station-podcasts" {
                                ActionButton(StationMessages.native("nav.dj"), systemImage: "wand.and.stars") {
                                    model.haptics.impact(.medium)
                                    Task {
                                        do { try await player.startDj(tracks: playbackList.filter(\.isPlayable), label: resolvedTitle) }
                                        catch { failure = error.localizedDescription }
                                    }
                                }
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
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
        .collectionPresentation(collectionControls)
        .playOnDevicePicker($remotePlaybackSelection)
        .sheet(item: $editingPlaylist) { target in
            PlaylistTracksEditorSheet(playlist: target.playlist, controls: collectionControls)
        }
        .sheet(isPresented: $reorderingPlaylists) {
            PlaylistOrderEditorSheet(controls: collectionControls)
        }
        .refreshable {
            await model.refreshCollection()
        }
        .searchable(
            text: $filterText,
            prompt: Text(filter != nil ? StationMessages.main("library.filterCollection") : StationMessages.shell("nav.search"))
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
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(TopSegment.allCases) { segment in
                    Chip(segment.title, isSelected: selectedSegment == segment) {
                        selectedSegment = segment
                    }
                }
            }
            .padding(.horizontal, design.density.gutter)
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder
    private var emptyView: some View {
        if activeID == "bookmarks" {
            ContentUnavailableView(
                collectionText("savedEntities.title"),
                systemImage: "bookmark",
                description: Text(collectionText("savedEntities.empty"))
            )
        } else if activeID == "playlists" {
            ContentUnavailableView(collectionText("playlists.empty"), systemImage: "music.note.list")
        } else if activeID?.hasPrefix("playlist:") == true {
            ContentUnavailableView(collectionText("playlistDetail.empty"), systemImage: "music.note.list")
        } else if activeID == "offline" {
            ContentUnavailableView(StationMessages.main("library.filterDownloaded"), systemImage: "arrow.down.circle")
        } else if !filterText.isEmpty || (isAlbums && activeAlbumFilter != .none) {
            ContentUnavailableView(collectionText("library.noCollectionMatches"), systemImage: "magnifyingglass")
        } else {
            ContentUnavailableView(StationMessages.shell("nav.library"), systemImage: "music.note.list")
        }
    }

    @ViewBuilder
    private func rowView(for item: CarItem, at playbackIdx: Int, list: [CarItem]) -> some View {
        if item.isBrowsable {
            NavigationLink(value: destination(for: item)) {
                HStack(spacing: 12) {
                    MediaArtwork(path: item.artworkURL, tier: .thumbnail, seed: item.title)
                        .frame(width: 44, height: 44)
                        .clipShape(.rect(cornerRadius: activeID == "artists" ? DesignTokens.radiusFull : DesignTokens.radiusSm))
                    MediaRow(
                        title: browsableTitle(item),
                        subtitle: item.subtitle,
                        duration: item.durationSec,
                        isDownloaded: false
                    ) { EmptyView() } trailing: { EmptyView() }
                }
            }
            .contextMenu {
                if activeID == "bookmarks" {
                    CollectionActionButtons(ref: item.id, title: item.title, actions: [], controls: collectionControls)
                } else if activeID == "playlists", let list = model.collection?.playlist(ref: item.id) {
                    playlistMenu(list)
                }
            }
        } else {
            SongRowView(
                item: item,
                isPlaying: isPlaying(item),
                isDownloaded: offline.isAvailableOffline(item),
                onTap: {
                    model.haptics.selection()
                    play(list, startingAt: playbackIdx)
                }
            ) {
                AnyView(songMenu(for: item))
            }
            .disabled(!item.isPlayable || (activeID == "radio" && !model.capabilities.contains(.radio)))
        }
    }

    private func destination(for item: CarItem) -> AppDestination {
        if item.id.hasPrefix("show:") || activeID == "bookmarks" {
            return .entity(item.id, title: item.title)
        }
        if item.id.hasPrefix("playlist:") {
            return .playlist(item.id, title: item.title)
        }
        return .librarySection(id: item.id, title: browsableTitle(item))
    }

    @ViewBuilder
    private func songMenu(for item: CarItem) -> some View {
        if item.isPlayable && activeID != "radio" {
            PlaybackRequestActions(item: item, actions: [.playNext, .addToQueue])
            PlayOnDeviceAction(item: item, selection: $remotePlaybackSelection)
            if model.canUseDj, item.kind != "podcast_episode" {
                Button {
                    Task { try? await player.startDj(tracks: [item], label: item.title) }
                } label: {
                    Label(StationMessages.main("musicExplorer.startDjFromSong"), systemImage: "wand.and.stars")
                }
                if player.djActive {
                    Button {
                        Task { try? await player.placeInDjRoute(tracks: [item], beforeQueueID: nil) }
                    } label: {
                        Label(StationMessages.main("autoMode.route.add"), systemImage: "plus.square.on.square")
                    }
                }
            }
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
                controls: collectionControls,
                keys: item.collectionKeys ?? [],
                metadataRef: item.stationFileRef,
                trackID: item.trackID
            )
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if activeID == "all-tracks" {
            ToolbarItem(placement: .topBarTrailing) {
                songsMenu
            }
        } else if activeID == "albums" {
            ToolbarItem(placement: .topBarTrailing) {
                albumsMenu
            }
        } else if activeID == "playlists" {
            if model.canReorderPlaylists, (model.collection?.playlists.count ?? 0) > 1 {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        reorderingPlaylists = true
                    } label: {
                        Label(collectionText("musicExplorer.edit"), systemImage: "arrow.up.arrow.down")
                    }
                }
            }
            if model.canEditPlaylists {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        collectionControls.sheet = .createPlaylist
                    } label: {
                        Label(collectionText("playlists.new"), systemImage: "plus")
                    }
                }
            }
        } else if let playlist {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if model.canEditPlaylists {
                        Button {
                            editingPlaylist = PlaylistEditTarget(playlist: playlist)
                        } label: {
                            Label(collectionText("musicExplorer.edit"), systemImage: "pencil")
                        }
                    }
                    playlistMenu(playlist, dismissOnDelete: true)
                    offlineActions
                } label: {
                    Label(collectionText("playlistDetail.ariaOptions"), systemImage: "ellipsis.circle")
                }
            }
        } else if let activeID, activeID != "overview" {
            ToolbarItem(placement: .topBarTrailing) {
                Menu { offlineActions } label: {
                    Label(StationMessages.shell("common.more"), systemImage: "ellipsis.circle")
                }
            }
        }
    }

    private var songsMenu: some View {
        Menu {
            Picker(collectionText("library.sortTitle"), selection: $songsSort) {
                Text(collectionText("library.sortRecent")).tag(LibrarySongsPolicy.Sort.recent)
                Text(collectionText("library.sortAZ")).tag(LibrarySongsPolicy.Sort.az)
                Text(collectionText("library.sortFavFirst")).tag(LibrarySongsPolicy.Sort.fav)
            }
            Section(collectionText("library.filterTitle")) {
                Toggle(
                    collectionText("library.filterDownloaded"),
                    isOn: Binding(
                        get: { songsFilter == LibrarySongsPolicy.downloadedFilter },
                        set: { songsFilter = $0 ? LibrarySongsPolicy.downloadedFilter : "all" }
                    )
                )
            }
            Section { offlineActions }
        } label: {
            Label(collectionText("library.sortTitle"), systemImage: "line.3.horizontal.decrease.circle")
        }
    }

    private var albumsMenu: some View {
        let genres = model.collection?.albumGenres ?? []
        let years = model.collection?.albumYears ?? []
        return Menu {
            Picker(collectionText("library.albumSortTitle"), selection: Binding(
                get: { hasAlbumBrowseMetadata ? albumsSort : SyncCollection.legacyAlbumSort(albumsSort) },
                set: { albumsSort = $0 }
            )) {
                ForEach(
                    hasAlbumBrowseMetadata ? AlbumBrowsePolicy.Sort.allCases : AlbumBrowsePolicy.legacySorts,
                    id: \.self
                ) { sort in
                    Text(collectionText("library.albumSort.\(sort.rawValue)")).tag(sort)
                }
            }
            if hasAlbumBrowseMetadata {
                Section(collectionText("library.albumFilterTitle")) {
                    albumFilterButton(collectionText("library.albumFilterAll"), filter: .none)
                    Menu(collectionText("library.albumFilterByGenre")) {
                        ForEach(genres, id: \.self) { g in albumFilterButton(g, filter: .genre(g)) }
                    }
                    .disabled(genres.isEmpty)
                    Menu(collectionText("library.albumFilterByYear")) {
                        ForEach(years, id: \.self) { y in albumFilterButton(String(y), filter: .year(y)) }
                    }
                    .disabled(years.isEmpty)
                }
            }
        } label: {
            Label(collectionText("library.albumSortTitle"), systemImage: "line.3.horizontal.decrease.circle")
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
                guard case let .paired(connection) = model.phase else { return }
                offline.pin(collectionID: activeID, items: playableItems, connection: connection)
            } label: {
                Label(StationMessages.main("library.filterDownloaded"), systemImage: "arrow.down.circle")
            }
            Button(role: .destructive) {
                offline.unpin(collectionID: activeID)
            } label: {
                Label(StationMessages.main("savedEntities.remove"), systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func playlistMenu(_ playlist: SyncPlaylist, dismissOnDelete: Bool = false) -> some View {
        DuplicatePlaylistButton(ref: playlist.ref, controls: collectionControls)
        if model.canEditPlaylists, let ids = model.collection?.playlistItemIDs(playlist) {
            if model.capabilities.contains(.playlistArtwork) {
                Button {
                    collectionControls.sheet = .playlistArtwork(playlist.ref)
                } label: {
                    Label(collectionText("playlistActions.changeCover"), systemImage: "photo")
                }
            }
            Button {
                collectionControls.sheet = .renamePlaylist(playlist, expectedIDs: ids)
            } label: {
                Label(collectionText("playlistActions.renameTitle"), systemImage: "pencil")
            }
            Button(role: .destructive) {
                collectionControls.confirmation = CollectionControls.Confirmation(
                    title: collectionText("playlistActions.deleteList"),
                    message: collectionText("playlistActions.deleteMsg", ["name": playlist.name]),
                    button: collectionText("playlistActions.deleteConfirm")
                ) {
                    Task {
                        await collectionControls.perform(
                            .deletePlaylist,
                            CommandRequest(ref: playlist.ref, expectedTrackIds: ids),
                            on: model,
                            completion: { if dismissOnDelete { dismiss() } }
                        )
                    }
                }
            } label: {
                Label(collectionText("playlistActions.deleteList"), systemImage: "trash")
            }
        }
    }

    private func play(_ items: [CarItem], startingAt idx: Int, shuffled: Bool = false) {
        Task {
            do {
                guard items.indices.contains(idx) else { return }
                if activeID == "radio" {
                    try await player.startRadio(from: items[idx])
                } else {
                    try await player.playCollection(items, startingAt: idx, title: resolvedTitle, shuffled: shuffled)
                }
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func isPlaying(_ item: CarItem) -> Bool {
        guard let cur = player.current else { return false }
        return cur.id == item.id || (cur.trackID != nil && cur.trackID == item.trackID)
    }

    private func browsableTitle(_ item: CarItem) -> String {
        switch item.id {
        case "all-tracks": collectionText("library.songs")
        case "bookmarks": collectionText("savedEntities.title")
        case "albums": collectionText("library.albums")
        case "artists": collectionText("library.artists")
        case "playlists": collectionText("library.playlists")
        default: item.title
        }
    }
}
