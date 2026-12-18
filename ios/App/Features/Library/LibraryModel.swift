import Foundation
import SoundsibleContract
import SoundsibleCore

/// The segments across the top of the Library tab. Each one but the overview
/// is a section of the synced collection.
enum LibraryTopSegment: String, CaseIterable, Identifiable {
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

/// The Library tab, or one section of the collection pushed from anywhere:
/// what it lists and in which order, what the listener may change there, and
/// how its rows play.
@MainActor
@Observable
final class LibraryModel {
    /// A pushed section; `nil` is the Library tab with its segment strip.
    let section: CollectionSection?
    let title: String
    var filterText = ""

    let collectionStore: CollectionStore
    private let session: StationSessionStore
    private let offline: OfflineStore
    private let preferences: PreferencesStore
    private let player: PlaybackController

    init(section: CollectionSection?, title: String, app: AppModel) {
        self.section = section
        self.title = title
        self.collectionStore = app.collectionStore
        self.session = app.session
        self.offline = app.offline
        self.preferences = app.preferences
        self.player = app.player
    }

    // MARK: - Browsing Preferences

    var selectedSegment: LibraryTopSegment {
        get { LibraryTopSegment(rawValue: preferences.librarySegment) ?? .overview }
        set { preferences.librarySegment = newValue.rawValue }
    }

    var songsSort: LibrarySongsPolicy.Sort {
        get { preferences.librarySongsSort }
        set { preferences.librarySongsSort = newValue }
    }

    var showsDownloadedSongsOnly: Bool {
        get { preferences.librarySongsFilter == LibrarySongsPolicy.downloadedFilter }
        set { preferences.librarySongsFilter = newValue ? LibrarySongsPolicy.downloadedFilter : "all" }
    }

    /// The album sort as the menu shows it: a legacy sort when the station
    /// sends no album browse metadata.
    var albumsSort: AlbumBrowsePolicy.Sort {
        get { hasAlbumBrowseMetadata ? preferences.libraryAlbumSort : SyncCollection.legacyAlbumSort(preferences.libraryAlbumSort) }
        set { preferences.libraryAlbumSort = newValue }
    }

    var availableAlbumSorts: [AlbumBrowsePolicy.Sort] {
        hasAlbumBrowseMetadata ? AlbumBrowsePolicy.Sort.allCases : AlbumBrowsePolicy.legacySorts
    }

    var activeAlbumFilter: AlbumBrowsePolicy.Filter {
        get { hasAlbumBrowseMetadata ? AlbumBrowsePolicy.Filter(stored: preferences.libraryAlbumFilter) : .none }
        set { preferences.libraryAlbumFilter = newValue.stored }
    }

    // MARK: - What Is Listed

    private var collection: SyncCollection? { collectionStore.collection }

    /// The collection section on screen, `nil` for the overview.
    var activeID: String? {
        if let section { return section.rawValue }
        return selectedSegment == .overview ? nil : selectedSegment.rawValue
    }

    var isTabRoot: Bool { section == nil }
    var playlist: SyncPlaylist? { activeID.flatMap { collection?.playlist(ref: $0) } }
    var playlistArtwork: MediaPath? { playlist.flatMap { collection?.playlistArtwork($0) } }
    var isSongs: Bool { activeID == CollectionSection.allTracks.rawValue }
    var isAlbums: Bool { activeID == CollectionSection.albums.rawValue }
    var isRadio: Bool { activeID == CollectionSection.radio.rawValue }
    var hasAlbumBrowseMetadata: Bool { collection?.hasAlbumBrowseMetadata == true }
    var albumGenres: [String] { collection?.albumGenres ?? [] }
    var albumYears: [Int] { collection?.albumYears ?? [] }

    var filter: BrowseCollectionFilter? {
        BrowseCollectionFilter(destination: activeID)
    }

    private var items: [PlayableItem] {
        guard let id = activeID else {
            return collection?.items(for: nil).items ?? []
        }
        if id == CollectionSection.offline.rawValue {
            let syncedSongs = collection?.items(in: .allTracks).items ?? []
            return syncedSongs.filter { offline.isAvailableOffline($0) }
        }
        return collection?.items(for: id).items ?? []
    }

    func displayedItems(locale: Locale) -> [PlayableItem] {
        if isAlbums {
            return collection?.libraryAlbums(sort: preferences.libraryAlbumSort, filter: activeAlbumFilter, locale: locale) ?? items
        }
        if isSongs {
            return collection?.librarySongs(sort: songsSort, filter: preferences.librarySongsFilter, locale: locale) ?? items
        }
        return items
    }

    func rows(locale: Locale) -> [BrowseCollectionFilter.Row] {
        BrowseCollectionFilter.rows(displayedItems(locale: locale), filter: filter, text: filterText)
    }

    private func playableItems(locale: Locale) -> [PlayableItem] {
        displayedItems(locale: locale).filter(\.isPlayable)
    }

    var resolvedTitle: String {
        if let section {
            if let playlist { return playlist.name }
            return collection?.items(in: section).title ?? title
        }
        return selectedSegment.title
    }

    var requiresStationUpdate: Bool { session.stationSession?.requiresUpdate == true }
    var collectionFailure: String? { collectionStore.collectionFailure }

    func isPlaying(_ item: PlayableItem) -> Bool { player.isCurrent(item) }
    func isDownloaded(_ item: PlayableItem) -> Bool { offline.isAvailableOffline(item) }

    func canPlay(_ item: PlayableItem) -> Bool {
        item.isPlayable && (!isRadio || session.capabilities.contains(.radio))
    }

    // MARK: - Rows

    func destination(for item: PlayableItem) -> Route {
        if item.id.hasPrefix("show:") || activeID == CollectionSection.bookmarks.rawValue {
            return .page(item.id, title: item.title)
        }
        if item.id.hasPrefix("playlist:") {
            return .playlist(item.id, title: item.title)
        }
        return .collection(CollectionSection(rawValue: item.id), title: browsableTitle(item))
    }

    func browsableTitle(_ item: PlayableItem) -> String {
        switch item.id {
        case "all-tracks": StationMessages.main("library.songs")
        case "bookmarks": StationMessages.main("savedEntities.title")
        case "albums": StationMessages.main("library.albums")
        case "artists": StationMessages.main("library.artists")
        case "playlists": StationMessages.main("library.playlists")
        default: item.title
        }
    }

    func playlist(ref: Ref) -> SyncPlaylist? { collection?.playlist(ref: ref) }
    func artistRef(for item: PlayableItem) -> Ref? { collection?.artistRef(for: item) }
    func albumRef(for item: PlayableItem) -> Ref? { collection?.albumRef(for: item) }
    func itemRef(for item: PlayableItem) -> Ref? { collection?.itemRef(for: item) }

    // MARK: - Permissions

    var canEditPlaylists: Bool { collectionStore.canEditPlaylists }

    var canReorderPlaylists: Bool {
        collectionStore.canReorderPlaylists && (collection?.playlists.count ?? 0) > 1
    }

    var canChangePlaylistArtwork: Bool { session.capabilities.contains(.playlistArtwork) }

    /// The track IDs a playlist edit must name, when this account may edit it.
    func editablePlaylistItemIDs(_ playlist: SyncPlaylist) -> [String]? {
        guard canEditPlaylists else { return nil }
        return collection?.playlistItemIDs(playlist)
    }

    // MARK: - Downloads

    var isDownloadingActive: Bool {
        activeID.map { offline.isDownloading($0) } ?? false
    }

    func canSaveOffline(locale: Locale) -> Bool {
        activeID != nil && !playableItems(locale: locale).isEmpty
    }

    func hasOfflineCopies(locale: Locale) -> Bool {
        playableItems(locale: locale).contains(where: offline.isAvailableOffline)
    }

    func saveOffline(locale: Locale) {
        guard let activeID, let connection = session.pairedConnection else { return }
        offline.pin(collectionID: activeID, items: playableItems(locale: locale), connection: connection)
    }

    func removeOffline() {
        guard let activeID else { return }
        offline.unpin(collectionID: activeID)
    }

    // MARK: - Playback

    func play(_ items: [PlayableItem], startingAt index: Int) async throws {
        guard items.indices.contains(index) else { return }
        if isRadio {
            try await player.radio.start(from: items[index])
        } else {
            try await player.playCollection(items, startingAt: index, title: resolvedTitle)
        }
    }

    func startRadio(from item: PlayableItem) async throws {
        try await player.radio.start(from: item)
    }

    func refresh() async {
        await collectionStore.refresh()
    }
}
