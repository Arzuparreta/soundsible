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

    /// The Library tiles: DJ when the station allows it, then the collection views.
    var shortcuts: [HomeShortcut] {
        var tiles: [HomeShortcut] = []
        if canUseDj {
            tiles.append(HomeShortcut(
                id: "dj",
                icon: .similarMusic,
                title: isDjActive ? StationMessages.main("autoMode.enter") : StationMessages.native("nav.dj"),
                route: .djWorkspace
            ))
        }
        tiles.append(HomeShortcut(
            id: "favourites",
            icon: .heart,
            title: StationMessages.shell("nav.favourites"),
            route: .collection(.favourites, title: StationMessages.shell("nav.favourites"))
        ))
        if offlineTrackCount > 0 {
            let title = StationMessages.main("library.filterDownloaded")
            tiles.append(HomeShortcut(
                id: "downloaded",
                icon: .download,
                title: title,
                count: offlineTrackCount,
                route: .collection(.offline, title: title)
            ))
        }
        return tiles
    }

    var resumeCandidate: ResumeBannerCandidate? { player.remote.resumeCandidate }
    var canUseDj: Bool { session.canUseDj }
    var isDjActive: Bool { player.dj.isActive }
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
    let icon: SoundsibleIcon
    let title: String
    var count: Int? = nil
    let route: Route
}
