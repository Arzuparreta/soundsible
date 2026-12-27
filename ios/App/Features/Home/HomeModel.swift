import Foundation
import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign

/// Home: the station's home page, the independent new-releases shelf, and
/// the synced favourites and playlists shown when the station cannot answer.
@MainActor
@Observable
final class HomeModel {
    private(set) var page: Page?
    private(set) var loading = true
    private(set) var failure: String?
    let discovery = DiscoveryPageState()

    private let session: StationSessionStore
    private let accountSettings: AccountSettingsStore
    private let collectionStore: CollectionStore
    private let client: SoundsibleClient
    private let offline: OfflineStore
    private let player: PlaybackController

    init(app: AppModel) {
        self.session = app.session
        self.accountSettings = app.accountSettings
        self.collectionStore = app.collectionStore
        self.client = app.client
        self.offline = app.offline
        self.player = app.player
    }

    /// Changes whenever the pairing does, so the home page loads again.
    var pairingGeneration: UUID { session.pairingGeneration }

    var releasesReadyRevision: UUID { accountSettings.newReleasesRevision }

    var releasesContext: DiscoveryPageState.Context? {
        guard session.capabilities.contains(.discoveryPages),
              let station = session.pairedConnection else { return nil }
        return .init(surface: .newReleases, owner: session.cacheOwner(for: station), revision: accountSettings.discoveryRevision)
    }

    /// The releases shelf, once it has loaded for the current context.
    var releases: Page? {
        guard let releasesContext, discovery.context == releasesContext,
              let releases = discovery.visiblePage,
              releases.sections.contains(where: { !$0.cards.isEmpty }) else { return nil }
        return releases
    }

    var hasPageContent: Bool {
        guard let page else { return false }
        return page.sections.contains(where: { !$0.cards.isEmpty }) || page.header != nil
    }

    // MARK: - Shortcuts

    /// The Library tiles, as on the web's Home: Songs, Albums, Artists,
    /// Favourites, Playlists, and Podcasts where the station has a directory.
    /// Downloaded follows when this phone holds offline copies.
    var shortcuts: [HomeShortcut] {
        func collection(_ section: CollectionSection, _ title: String, _ glyph: LibraryHubGlyph) -> HomeShortcut {
            HomeShortcut(id: section.rawValue, glyph: glyph, title: title, route: .collection(section, title: title))
        }
        var tiles = [
            collection(.allTracks, StationMessages.main("library.songs"), .songs),
            collection(.albums, StationMessages.main("library.albums"), .icon(.album)),
            collection(.artists, StationMessages.main("library.artists"), .icon(.artist)),
            collection(.favourites, StationMessages.shell("nav.favourites"), .icon(.heart)),
            collection(.playlists, StationMessages.main("library.playlists"), .icon(.playlist)),
        ]
        if AppTabID.podcasts.isAvailable(in: session) {
            tiles.append(HomeShortcut(
                id: "podcasts", glyph: .podcasts, title: StationMessages.main("library.podcasts"),
                route: .destination(.podcasts)
            ))
        }
        if offlineTrackCount > 0 {
            var downloaded = collection(.offline, StationMessages.main("library.filterDownloaded"), .icon(.download))
            downloaded.count = offlineTrackCount
            tiles.append(downloaded)
        }
        return tiles
    }

    var resumeCandidate: ResumeBannerCandidate? { player.remote.resumeCandidate }
    var offlineTrackCount: Int { offline.library.tracks.count }

    // MARK: - Offline Fallback

    var collection: SyncCollection? { collectionStore.collection }

    var favourites: [PlayableItem] {
        collection?.items(in: .favourites).items ?? []
    }

    var recentPlaylists: [SyncPlaylist] {
        Array(collection?.playlists.prefix(6) ?? [])
    }

    func trackCount(of playlist: SyncPlaylist) -> Int {
        collection?.items(for: playlist.ref).items.count ?? 0
    }

    func artwork(of playlist: SyncPlaylist) -> MediaPath? {
        collection?.playlistArtwork(playlist)
    }

    // MARK: - Loading

    func loadHome(refresh: Bool) async {
        guard session.pairedConnection != nil else { return }
        if page == nil || refresh { loading = true }
        failure = nil
        do {
            page = try await client.homePage()
            loading = false
        } catch {
            loading = false
            if page == nil { failure = error.localizedDescription }
        }
    }

    func loadReleases(refresh: Bool) async {
        guard let context = releasesContext, let station = session.pairedConnection else { return }
        await discovery.load(context, client: client, station: station, refresh: refresh) {
            self.releasesContext == context
        }
    }

    func handleReleasesReady() async {
        guard discovery.shouldAcceptFeedReadyPush else { return }
        await loadReleases(refresh: false)
    }

    func refresh() async {
        async let home: Void = loadHome(refresh: true)
        async let releases: Void = loadReleases(refresh: true)
        _ = await (home, releases)
        await collectionStore.refresh()
    }
}

/// One tile of Home's Library section.
struct HomeShortcut: Identifiable {
    let id: String
    let glyph: LibraryHubGlyph
    let title: String
    var count: Int? = nil
    let route: Route
}
