import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct HomeScreen: View {
    @State private var model: HomeModel
    @State private var interactions = PageInteractionController()
    @State private var expandedShelf: PageRenderer.ExpandedShelf?
    private let design = DesignAppearance()

    init(model: HomeModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        StationPageScrollView {
            if let candidate = model.resumeCandidate {
                ResumeBannerCard(candidate: candidate)
                    .padding(.horizontal, design.density.gutter)
            }

            quickAccessShortcuts

            if let page = model.page, model.hasPageContent {
                PageRenderer(page: page, interactions: interactions)
            } else if model.loading {
                PageSkeletonPlaceholder(layouts: [.rail(count: 4), .rows(count: 4)])
            } else if let failure = model.failure {
                offlineFallbackOrError(failure)
            }

            if let releases = model.releases {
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
                NavigationLink(value: Route.settings) {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel(StationMessages.shell("nav.settings"))
            }
        }
        .navigationDestination(item: $expandedShelf) { shelf in
            ExpandedShelfView(page: model.discovery.visiblePage, shelf: shelf, interactions: interactions)
        }
        .pageInteractions(interactions)
        .task(id: model.pairingGeneration) {
            await model.loadHome(refresh: false)
        }
        .task(id: model.releasesContext) {
            await model.loadReleases(refresh: false)
        }
        .refreshable {
            await model.refresh()
        }
    }

    private var quickAccessShortcuts: some View {
        ScrollableChipBar {
            if model.canUseDj {
                NavigationLink(value: Route.djWorkspace) {
                    Label(
                        model.isDjActive ? StationMessages.main("autoMode.enter") : StationMessages.native("nav.dj"),
                        systemImage: "wand.and.stars"
                    )
                    .chipChrome()
                }
                .buttonStyle(.plain)
            }
            NavigationLink(value: Route.collection(.favourites, title: StationMessages.shell("nav.favourites"))) {
                Label(StationMessages.shell("nav.favourites"), systemImage: "heart")
                    .chipChrome()
            }
            .buttonStyle(.plain)
            if model.offlineTrackCount > 0 {
                NavigationLink(value: Route.collection(.offline, title: StationMessages.main("library.filterDownloaded"))) {
                    Label("\(StationMessages.main("library.filterDownloaded")) (\(model.offlineTrackCount))", systemImage: "arrow.down.circle")
                        .chipChrome()
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func offlineFallbackOrError(_ error: String) -> some View {
        if model.collection != nil {
            let favs = model.favourites
            let recentPlaylists = model.recentPlaylists
            VStack(alignment: .leading, spacing: 16) {
                RetryNoticeBanner(tone: .neutral, message: error, gutterPadded: false) {
                    Task { await model.loadHome(refresh: false) }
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
                                NavigationLink(value: Route.playlist(playlist.ref, title: playlist.name)) {
                                    ArtworkMediaRow(
                                        title: playlist.name,
                                        subtitle: "\(model.trackCount(of: playlist))",
                                        artwork: model.artwork(of: playlist)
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
                Task { await model.loadHome(refresh: false) }
            }
        }
    }
}

struct ResumeBannerCard: View {
    @Environment(PlaybackController.self) private var player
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
                Task { await player.remote.transferHere(from: candidate.deviceID) }
            },
            dismissLabel: StationMessages.shell("resumeBanner.no"),
            onDismiss: {
                player.remote.dismissResumeBanner(candidate)
            }
        )
    }
}
