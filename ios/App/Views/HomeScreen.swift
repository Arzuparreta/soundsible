import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct HomeScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @Environment(OfflineStore.self) private var offline

    @State private var page: Page?
    @State private var loading = true
    @State private var failure: String?
    @State private var discovery = DiscoveryPageState()
    @State private var interactions = PageInteractionController()
    @State private var expandedShelf: PageRenderer.ExpandedShelf?
    private let design = DesignAppearance()

    private var releasesContext: DiscoveryPageState.Context? {
        guard model.capabilities.contains(.discoveryPages),
              let station = model.pairedConnection else { return nil }
        return .init(surface: .newReleases, owner: model.cacheOwner(for: station), revision: model.discoveryRevision)
    }

    var body: some View {
        StationPageScrollView {
            if let candidate = player.activeResumeCandidate {
                ResumeBannerCard(candidate: candidate)
                    .padding(.horizontal, design.density.gutter)
            }

            quickAccessShortcuts

            if let page, page.sections.contains(where: { !$0.cards.isEmpty }) || page.header != nil {
                PageRenderer(page: page, interactions: interactions)
            } else if loading {
                PageSkeletonPlaceholder(layouts: [.rail(count: 4), .rows(count: 4)])
            } else if let failure {
                offlineFallbackOrError(failure)
            }

            if let releasesContext, discovery.context == releasesContext,
               let releases = discovery.visiblePage,
               releases.sections.contains(where: { !$0.cards.isEmpty }) {
                PageRenderer(
                    page: releases.preview(),
                    interactions: interactions,
                    isSectionExpanded: { _ in false },
                    expandableSections: releases.expandableSectionIDs(limit: 5),
                    onExpandSection: { section, title in
                        expandedShelf = PageRenderer.ExpandedShelf(id: section.id, title: title)
                    }
                )
            }
        }
        .navigationTitle(StationMessages.shell("nav.home"))
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: AppDestination.settings) {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel(StationMessages.shell("nav.settings"))
            }
        }
        .navigationDestination(item: $expandedShelf) { shelf in
            ExpandedShelfView(page: discovery.visiblePage, shelf: shelf, interactions: interactions)
        }
        .pageInteractions(interactions)
        .task(id: model.pairingGeneration) {
            await loadHome(refresh: false)
        }
        .task(id: releasesContext) {
            await loadReleases(refresh: false)
        }
        .refreshable {
            async let homeTask: Void = loadHome(refresh: true)
            async let relTask: Void = loadReleases(refresh: true)
            _ = await (homeTask, relTask)
            await model.refreshCollection()
        }
    }

    private var quickAccessShortcuts: some View {
        ScrollableChipBar {
            if model.canUseDj {
                NavigationLink(value: AppDestination.djWorkspace) {
                    Label(
                        player.djActive ? StationMessages.main("autoMode.enter") : StationMessages.native("nav.dj"),
                        systemImage: "wand.and.stars"
                    )
                    .chipChrome()
                }
                .buttonStyle(.plain)
            }
            NavigationLink(value: AppDestination.librarySection(id: "favourites", title: StationMessages.shell("nav.favourites"))) {
                Label(StationMessages.shell("nav.favourites"), systemImage: "heart")
                    .chipChrome()
            }
            .buttonStyle(.plain)
            if !offline.library.tracks.isEmpty {
                NavigationLink(value: AppDestination.librarySection(id: "offline", title: StationMessages.main("library.filterDownloaded"))) {
                    Label("\(StationMessages.main("library.filterDownloaded")) (\(offline.library.tracks.count))", systemImage: "arrow.down.circle")
                        .chipChrome()
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func offlineFallbackOrError(_ error: String) -> some View {
        if let collection = model.collection {
            let favs = collection.items(for: "favourites").items
            let recentPlaylists = collection.playlists.prefix(6)
            VStack(alignment: .leading, spacing: 16) {
                RetryNoticeBanner(tone: .neutral, message: error, gutterPadded: false) {
                    Task { await loadHome(refresh: false) }
                }
                TrackListSection(
                    title: StationMessages.shell("nav.favourites"),
                    items: favs,
                    collectionTitle: StationMessages.shell("nav.favourites"),
                    limit: 10,
                    interactions: interactions
                )
                if !recentPlaylists.isEmpty {
                    SectionView(title: StationMessages.main("playlists.title")) {
                        LazyVStack(spacing: 8) {
                            ForEach(recentPlaylists, id: \.ref) { playlist in
                                NavigationLink(value: AppDestination.playlist(playlist.ref, title: playlist.name)) {
                                    ArtworkMediaRow(
                                        title: playlist.name,
                                        subtitle: "\(collection.items(for: playlist.ref).items.count)",
                                        artwork: collection.playlistArtwork(playlist)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, design.density.gutter)
        } else {
            LoadFailureView(message: error) {
                Task { await loadHome(refresh: false) }
            }
        }
    }

    private func loadHome(refresh: Bool) async {
        guard model.pairedConnection != nil else { return }
        if page == nil || refresh { loading = true }
        failure = nil
        do {
            page = try await model.client.homePage()
            loading = false
        } catch {
            loading = false
            if page == nil { failure = error.localizedDescription }
        }
    }

    private func loadReleases(refresh: Bool) async {
        guard let context = releasesContext, let station = model.pairedConnection else { return }
        await discovery.load(context, client: model.client, station: station, refresh: refresh) {
            releasesContext == context
        }
    }
}

struct ResumeBannerCard: View {
    @Environment(PlayerModel.self) private var player
    let candidate: ResumeBannerCandidate

    var body: some View {
        let title = StationMessages.shell("resumeBanner.fromDevice", params: ["device": candidate.deviceName])
        let bodyText = "\(candidate.trackTitle) · \(candidate.artist)"
        NoticeBanner(
            tone: .accent,
            title: title,
            message: bodyText,
            systemImage: "hifispeaker.and.homepod",
            actionTitle: StationMessages.shell("resumeBanner.resume"),
            onAction: {
                Task { await player.transferHere(from: candidate.deviceID) }
            },
            dismissLabel: StationMessages.shell("resumeBanner.no"),
            onDismiss: {
                player.dismissResumeBanner(candidate)
            }
        )
    }
}
