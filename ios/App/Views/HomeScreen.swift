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
              case let .paired(station) = model.phase else { return nil }
        return .init(surface: .newReleases, owner: model.cacheOwner(for: station), revision: model.discoveryRevision)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: design.density.spaceLg) {
                StationUpdateBanner()
                    .padding(.horizontal, design.density.gutter)

                if let candidate = player.activeResumeCandidate {
                    ResumeBannerCard(candidate: candidate)
                        .padding(.horizontal, design.density.gutter)
                }

                quickAccessShortcuts
                    .padding(.horizontal, design.density.gutter)

                if let page, page.sections.contains(where: { !$0.cards.isEmpty }) || page.header != nil {
                    PageRenderer(page: page, interactions: interactions)
                } else if loading {
                    VStack(spacing: 18) {
                        SkeletonSection(layout: .rail(count: 4), loadingLabel: StationMessages.shell("common.loading"))
                        SkeletonSection(layout: .rows(count: 4), loadingLabel: StationMessages.shell("common.loading"))
                    }
                    .padding(.horizontal, design.density.gutter)
                } else if let failure {
                    offlineFallbackOrError(failure)
                }

                if let releasesContext, discovery.context == releasesContext,
                   let releases = discovery.visiblePage,
                   releases.sections.contains(where: { !$0.cards.isEmpty }) {
                    PageRenderer(
                        page: preview(of: releases),
                        interactions: interactions,
                        expandableSections: Set(releases.sections.filter { $0.cards.count > 5 }.map(\.id)),
                        onExpandSection: { section, title in
                            expandedShelf = PageRenderer.ExpandedShelf(id: section.id, title: title)
                        }
                    )
                }
            }
            .padding(.vertical, 12)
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
            expandedReleasesView(shelf)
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
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                if model.canUseDj {
                    NavigationLink(value: AppDestination.djWorkspace) {
                        Label(
                            player.djActive ? StationMessages.main("autoMode.enter") : StationMessages.native("nav.dj"),
                            systemImage: "wand.and.stars"
                        )
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.thinMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                NavigationLink(value: AppDestination.librarySection(id: "favourites", title: StationMessages.shell("nav.favourites"))) {
                    Label(StationMessages.shell("nav.favourites"), systemImage: "heart")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.thinMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                if !offline.library.tracks.isEmpty {
                    NavigationLink(value: AppDestination.librarySection(id: "offline", title: StationMessages.main("library.filterDownloaded"))) {
                        Label("\(StationMessages.main("library.filterDownloaded")) (\(offline.library.tracks.count))", systemImage: "arrow.down.circle")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.thinMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder
    private func offlineFallbackOrError(_ error: String) -> some View {
        if let collection = model.collection {
            let favs = collection.items(for: "favourites").items
            let recentPlaylists = collection.playlists.prefix(6)
            VStack(alignment: .leading, spacing: 16) {
                NoticeBanner(tone: .neutral, message: error, actionTitle: StationMessages.shell("common.retry")) {
                    Task { await loadHome(refresh: false) }
                }
                if !favs.isEmpty {
                    SectionView(title: StationMessages.shell("nav.favourites")) {
                        LazyVStack(spacing: 8) {
                            ForEach(Array(favs.prefix(10).enumerated()), id: \.offset) { idx, item in
                                SongRowView(
                                    item: item,
                                    isPlaying: player.current?.id == item.id,
                                    isDownloaded: offline.isAvailableOffline(item),
                                    onTap: { Task { try? await player.playCollection(favs, startingAt: idx, title: StationMessages.shell("nav.favourites")) } }
                                ) {
                                    AnyView(PlaybackRequestActions(item: item, actions: [.playNext, .addToQueue]))
                                }
                            }
                        }
                    }
                }
                if !recentPlaylists.isEmpty {
                    SectionView(title: StationMessages.main("playlists.title")) {
                        LazyVStack(spacing: 8) {
                            ForEach(recentPlaylists, id: \.ref) { playlist in
                                NavigationLink(value: AppDestination.playlist(playlist.ref, title: playlist.name)) {
                                    ArtworkMediaRow(
                                        title: playlist.name,
                                        subtitle: "\(collection.items(for: playlist.ref).items.count)",
                                        artwork: collection.playlistArtwork(playlist),
                                        duration: nil,
                                        isDownloaded: false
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
            VStack(spacing: 12) {
                ContentUnavailableView(
                    StationMessages.shell("common.loadFailed"),
                    systemImage: "wifi.exclamationmark",
                    description: Text(error)
                )
                Button(StationMessages.shell("common.retry")) {
                    Task { await loadHome(refresh: false) }
                }
            }
        }
    }

    @ViewBuilder
    private func expandedReleasesView(_ shelf: PageRenderer.ExpandedShelf) -> some View {
        ScrollView {
            if let releases = discovery.visiblePage,
               let section = releases.sections.first(where: { $0.id == shelf.id }),
               !section.cards.isEmpty {
                PageRenderer(
                    page: PageRenderer.expandedPage(releases, section: section),
                    interactions: interactions
                )
            } else {
                ContentUnavailableView(StationMessages.main("searchHome.sectionEmpty"), systemImage: "music.note.list")
            }
        }
        .navigationTitle(shelf.title)
        .navigationBarTitleDisplayMode(.inline)
        .pageInteractions(interactions)
    }

    private func preview(of page: Page) -> Page {
        var copy = page
        for idx in copy.sections.indices {
            copy.sections[idx].cards = Array(copy.sections[idx].cards.prefix(5))
        }
        return copy
    }

    private func loadHome(refresh: Bool) async {
        guard case .paired = model.phase else { return }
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
        guard let context = releasesContext, case let .paired(station) = model.phase else { return }
        await discovery.load(context, client: model.client, station: station, refresh: refresh) {
            releasesContext == context
        }
    }
}

struct ResumeBannerCard: View {
    @Environment(PlayerModel.self) private var player
    let candidate: ResumeBannerCandidate

    var body: some View {
        let title = StationMessages.text(
            Message(catalogue: "shell", key: "resumeBanner.fromDevice", params: ["device": candidate.deviceName])
        )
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
