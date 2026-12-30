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

            HomeShortcutsSection(
                title: StationMessages.main("savedEntities.library"),
                shortcuts: model.shortcuts,
                seeAll: .destination(.library)
            )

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
                    IconView(.navigationSettings)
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
        .onChange(of: model.releasesReadyRevision) {
            Task { await model.handleReleasesReady() }
        }
        .refreshable {
            await model.refresh()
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
            .padding(.horizontal, design.density.gutter)
        }
    }
}
