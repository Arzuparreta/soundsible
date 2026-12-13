import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct ContentPageScreen: View {
    enum Destination: Hashable {
        case home
        case search
        case podcasts
        case entity(Ref, title: String)
    }

    private struct DiscoveryLoadID: Equatable {
        let context: DiscoveryPageState.Context?
        let refresh: UUID?
    }

    private struct DiscoveryShelf: Hashable {
        let id: String
        let title: String
    }

    private let shelfPreviewCount = 5

    private struct SearchLookup: Equatable {
        let term: String
        let mode: SearchMode
    }

    private struct DownloadContext: Equatable {
        let pairing: UUID
        let account: String?
        let destination: Destination
        let search: SearchLookup?
        let category: MusicSearchCategory
        let shelf: DiscoveryShelf?
    }

    let destination: Destination

    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @Environment(OfflineStore.self) private var offline
    @Environment(\.locale) private var locale
    @State private var remotePlaybackSelection: PlayOnDeviceSelection?
    @State private var query = ""
    @State private var searchCategory = MusicSearchCategory.all
    @State private var searchesYouTube = false
    @State private var submittedYouTubeTerm: String?
    @State private var episodeQuery = ""
    @State private var stationDownloadsOnly = false
    @State private var page: Page?
    @State private var loadedSearch: SearchLookup?
    @State private var failure: String?
    @State private var actionFailure: String?
    @State private var loading = false
    @State private var nextPageLoading = false
    @State private var requestID = UUID()
    @State private var collectionControls = CollectionControls()
    @State private var pendingCommands: Set<Ref> = []
    @State private var downloads = CatalogDownloadState()
    @State private var discovery = DiscoveryPageState()
    @State private var expandedShelf: DiscoveryShelf?
    @State private var refreshTicket: UUID?
    @State private var consumedRefresh: UUID?

    var body: some View {
        Group {
            if destination == .podcasts {
                PodcastsView { page in renderPage(page) }
                    .id(model.podcastDirectoryOwner)
            } else {
                contentPage
            }
        }
        .collectionPresentation(collectionControls)
        .playOnDevicePicker(remotePlaybackBinding(for: nil))
        .modifier(downloadPresentation(for: nil))
        .onChange(of: downloadContext) { _, _ in
            remotePlaybackSelection = nil
            downloads.clear()
        }
        .modifier(ContentActionFailure(message: $actionFailure))
    }

    private struct ContentActionFailure: ViewModifier {
        @Binding var message: String?

        func body(content: Content) -> some View {
            content.alert("Could not complete the action", isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
        }
    }

    private var contentPage: some View {
        Group {
            if destination == .search, let owner = model.searchHistoryOwner {
                SearchHistoryView(
                    owner: owner, query: $query, recordsMusic: !usesYouTubeSearch,
                    prompt: usesYouTubeSearch ? StationMessages.main("search.searchInYt") : "Songs, artists, albums",
                    submit: submitSearch
                ) { results }
                    .id(owner)
            } else if page?.kind == .show {
                podcastShowResults
            } else {
                results
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if destination == .search, supportsYouTubeSearch {
                ToolbarItem(placement: .topBarTrailing) {
                    if usesYouTubeSearch {
                        Button(StationMessages.main("search.backToMusic"), systemImage: "music.note") {
                            selectSearchSource(youtube: false)
                        }
                    } else {
                        Button(StationMessages.main("search.searchInYt"), systemImage: "play.rectangle") {
                            selectSearchSource(youtube: true)
                        }
                    }
                }
            }
            if page?.kind == .show {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Toggle(StationMessages.main("podcastShow.downloadedOnStation"), isOn: $stationDownloadsOnly)
                    } label: {
                        Label(StationMessages.main("podcastShow.episodeFilters"), systemImage: stationDownloadsOnly
                              ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                }
            }
            if showsDiscover {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        refreshTicket = UUID()
                    } label: {
                        Label(discoveryText("searchHome.refresh"), systemImage: "arrow.clockwise")
                    }
                    .disabled(discovery.loading)
                }
            }
        }
        .task(id: stationDownloadsOnly) {
            if stationDownloadsOnly { await model.refreshCollection() }
        }
        .navigationDestination(item: $expandedShelf) { shelf in
            expandedDiscoveryShelf(shelf)
        }
        .onChange(of: searchTerm) { _, term in
            if submittedYouTubeTerm != term { submittedYouTubeTerm = nil }
        }
        .task(id: searchLookup) {
            if destination != .search || loadedSearch != searchLookup {
                await load(debounced: destination == .search)
            }
        }
        .task(id: DiscoveryLoadID(context: discoveryContext, refresh: refreshTicket)) {
            guard let context = discoveryContext else { return }
            let refresh = refreshTicket != consumedRefresh
            consumedRefresh = refreshTicket
            if refresh || discovery.context != context || discovery.page == nil
                || discovery.page?.revalidating == true {
                await loadDiscovery(refresh: refresh)
            }
        }
        .refreshable {
            if showsDiscover {
                await loadDiscovery(refresh: true)
            } else {
                async let primary: Void = load(refresh: page?.kind == .show)
                async let releases: Void = loadDiscovery(refresh: true)
                _ = await (primary, releases)
            }
            await model.refreshCollection()
        }
        .safeAreaInset(edge: .bottom) {
            if showsDiscover { feedbackUndo }
        }
    }

    private var searchTerm: String { SearchHistoryPolicy.trimmedQuery(query) }
    private var supportsYouTubeSearch: Bool { model.capabilities.contains(.youtubeSearchPages) }

    private var linkedVideoID: String? {
        supportsYouTubeSearch ? YouTubeInput.videoID(searchTerm) : nil
    }

    private var usesYouTubeSearch: Bool {
        supportsYouTubeSearch && (searchesYouTube || linkedVideoID != nil)
    }

    private var searchLookup: SearchLookup? {
        guard destination == .search, let term = SearchHistoryPolicy.committedQuery(searchTerm) else { return nil }
        if let linkedVideoID { return SearchLookup(term: linkedVideoID, mode: .youtubeVideo) }
        guard usesYouTubeSearch else { return SearchLookup(term: term, mode: .music) }
        guard term == submittedYouTubeTerm else { return nil }
        if let id = YouTubeInput.videoID(term, allowVideoID: true) {
            return SearchLookup(term: id, mode: .youtubeVideo)
        }
        return SearchLookup(term: term, mode: .youtube)
    }

    private func submitSearch() {
        if usesYouTubeSearch { submittedYouTubeTerm = searchTerm }
    }

    private func selectSearchSource(youtube: Bool) {
        searchesYouTube = youtube
        if youtube {
            submitSearch()
        } else {
            submittedYouTubeTerm = nil
            if linkedVideoID != nil { query = "" }
        }
    }

    private var showsDiscover: Bool {
        destination == .search && searchTerm.isEmpty && model.capabilities.contains(.discoveryPages)
    }

    private var discoveryContext: DiscoveryPageState.Context? {
        guard model.capabilities.contains(.discoveryPages),
              case let .paired(station) = model.phase else { return nil }
        if showsDiscover {
            return .init(surface: .discover, owner: model.cacheOwner(for: station), revision: model.discoveryRevision)
        }
        if destination == .home {
            return .init(surface: .newReleases, owner: model.cacheOwner(for: station), revision: model.discoveryRevision)
        }
        return nil
    }

    private var discoveryPage: Page? {
        guard let context = discoveryContext, discovery.context == context else { return nil }
        return discovery.visiblePage
    }

    private var title: String {
        switch destination {
        case .home: StationMessages.shell("nav.home")
        case .search: showsDiscover ? StationMessages.shell("nav.search") : "Search"
        case .podcasts: StationMessages.main("nav.podcasts")
        case let .entity(_, fallback): page?.title ?? fallback
        }
    }

    private var results: some View {
        ScrollView {
            if showsDiscover {
                discoveryResults
            } else if destination == .search {
                searchResults
            } else {
                primaryResults
                if destination == .home, discoveryContext != nil {
                    discoveryResults
                }
            }
        }
        .id(searchCategory)
        .padding(.top, 12)
        .safeAreaInset(edge: .top, spacing: 0) {
            if destination == .search, searchLookup?.mode == .music {
                MusicSearchCategoryPicker(selection: $searchCategory)
                    .padding(.vertical, 8)
                    .background(.bar)
            }
        }
    }

    @ViewBuilder
    private var searchResults: some View {
        if let lookup = searchLookup {
            if loadedSearch != lookup || loading {
                ProgressView().padding()
            } else if let failure {
                loadFailure(failure)
            } else if let page {
                let filtered = lookup.mode == .music ? searchCategory.project(page) : page
                if filtered.sections.isEmpty {
                    if lookup.mode == .music {
                        ContentUnavailableView.search(text: searchTerm)
                    } else {
                        ContentUnavailableView(StationMessages.main("search.ytNoResults"), systemImage: "play.rectangle")
                    }
                } else {
                    renderPage(filtered)
                }
                if filtered.partial {
                    partialResults
                }
            }
        } else if usesYouTubeSearch, SearchHistoryPolicy.committedQuery(searchTerm) != nil {
            Text(StationMessages.text(Message(catalogue: "native", key: "search.submitYouTube", params: [:])))
                .foregroundStyle(.secondary)
                .padding()
        }
    }

    @ViewBuilder
    private var podcastShowResults: some View {
        if page?.sections.contains(where: { $0.id == "episodes" && !$0.cards.isEmpty }) == true {
            results.searchable(
                text: $episodeQuery, placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text(StationMessages.main("library.filterLoadedEpisodes"))
            )
        } else {
            results
        }
    }

    @ViewBuilder
    private func podcastEpisodes(_ page: Page) -> some View {
        let filtered = PodcastShowFilter(
            page: page, query: episodeQuery, downloadedOnly: stationDownloadsOnly,
            stationEpisodeGUIDs: stationDownloadsOnly ? (model.collection?.stationPodcastEpisodeGUIDs ?? []) : []
        )
        renderPage(filtered.page)
        switch filtered.emptyState {
        case .noEpisodes:
            ContentUnavailableView(StationMessages.main("podcastShow.empty"), systemImage: "headphones")
        case .noDownloads:
            ContentUnavailableView {
                Label(StationMessages.main("podcastShow.noDownloaded"), systemImage: "arrow.down.circle")
            } description: {
                EmptyView()
            } actions: {
                Button(StationMessages.main("podcastShow.showAll")) { stationDownloadsOnly = false }
            }
        case .noMatches:
            ContentUnavailableView(StationMessages.main("library.noCollectionMatches"), systemImage: "magnifyingglass")
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder
    private var primaryResults: some View {
        if let page, page.kind == .show || page.sections.contains(where: { !$0.cards.isEmpty }) || page.header != nil {
            if page.kind == .show {
                podcastEpisodes(page)
            } else {
                renderPage(page)
            }
            if page.partial {
                partialResults
            }
            if page.cursor != nil {
                Button(page.kind == .show ? StationMessages.main("podcastShow.loadMore") : String(localized: "Load more")) {
                    Task { await loadNextPage() }
                }
                    .disabled(nextPageLoading)
                    .padding()
            }
        } else if loading {
            ProgressView().padding()
        } else if let failure {
            loadFailure(failure)
        }
    }

    private var partialResults: some View {
        Label("Some results are unavailable", systemImage: "exclamationmark.circle")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func loadFailure(_ failure: String) -> some View {
        ContentUnavailableView(
            StationMessages.shell("common.loadFailed"), systemImage: "wifi.exclamationmark",
            description: Text(failure)
        )
        Button(StationMessages.shell("common.retry")) { Task { await load() } }
    }

    @ViewBuilder
    private var discoveryResults: some View {
        if let page = discoveryPage {
            let expandable = Set(page.sections.filter { $0.cards.count > shelfPreviewCount }.map(\.id))
            renderPage(preview(of: page), expandable: expandable)
            if let notice = page.notice.map(StationMessages.text), !notice.isEmpty {
                Text(notice).font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
            } else if showsDiscover, !page.partial, !discovery.loading, page.sections.allSatisfy({ $0.cards.isEmpty }),
                      discovery.failure == nil {
                ContentUnavailableView(discoveryText("searchHome.empty"), systemImage: "sparkles")
            }
            if page.partial, discovery.failure == nil {
                discoveryRetry(discoveryText("searchHome.error"))
            }
        }
        if discovery.loading, showsDiscover {
            ProgressView(discoveryText("searchHome.preparing")).padding()
        } else if discoveryContext == discovery.context, let failure = discovery.failure {
            discoveryRetry(failure)
        }
    }

    private func discoveryRetry(_ message: String) -> some View {
        VStack(spacing: 8) {
            Text(message).font(.footnote).foregroundStyle(.secondary)
            Button(StationMessages.shell("common.retry")) { refreshTicket = UUID() }
                .disabled(discovery.loading)
        }
        .padding()
    }

    @ViewBuilder
    private func expandedDiscoveryShelf(_ shelf: DiscoveryShelf) -> some View {
        let section = discoveryPage?.sections.first(where: { $0.id == shelf.id })
        ScrollView {
            if let page = discoveryPage, let section, !section.cards.isEmpty {
                renderPage(expansion(of: section, in: page))
            } else {
                ContentUnavailableView(discoveryText("searchHome.sectionEmpty"), systemImage: "music.note.list")
            }
        }
        .padding(.top, 12)
        .navigationTitle(shelf.title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { feedbackUndo }
        .collectionPresentation(collectionControls)
        .playOnDevicePicker(remotePlaybackBinding(for: shelf))
        .modifier(downloadPresentation(for: shelf))
        .modifier(ContentActionFailure(message: $actionFailure))
    }

    private func preview(of page: Page) -> Page {
        var preview = page
        for index in preview.sections.indices {
            preview.sections[index].cards = Array(page.sections[index].cards.prefix(shelfPreviewCount))
        }
        return preview
    }

    private func expansion(of section: PageSection, in page: Page) -> Page {
        var expansion = page
        var section = section
        section.title = nil
        if section.layout == .rail { section.layout = .grid }
        expansion.sections = [section]
        return expansion
    }

    private func renderPage(_ page: Page, expandable: Set<String> = []) -> some View {
        PageView(page: page, message: { message in
            guard page.kind == .podcasts, let country = message.params["country"] else {
                return StationMessages.text(message)
            }
            var localized = message
            localized.params["country"] = locale.localizedString(forRegionCode: country.uppercased()) ?? country.uppercased()
            return StationMessages.text(localized)
        }, sectionAction: { section in
            if page.kind == .search {
                return AnyView(MusicSearchSectionAction(section: section, selection: $searchCategory))
            }
            guard expandable.contains(section.id) else { return nil }
            let title = section.title.map(StationMessages.text) ?? ""
            let seeAll = StationMessages.shell("searchHome.seeAll")
            return AnyView(Button(seeAll) {
                expandedShelf = DiscoveryShelf(id: section.id, title: title)
            }
            .font(.subheadline)
            .accessibilityLabel("\(seeAll) \(title)"))
        }) { path in
            MediaArtwork(path: path)
        } content: { section, index, large in
            card(section, index: index, large: large, page: page)
        } headerActions: { header in
            if let ref = page.ref {
                commandButtons(header.actions, ref: ref, title: header.title, keys: header.collectionKeys ?? [])
            }
        }
    }

    @ViewBuilder
    private func card(_ section: PageSection, index: Int, large: Bool, page: Page) -> some View {
        let value = section.cards[index]
        if value.actions.contains(.open) {
            if value.ref.hasPrefix("playlist:") {
                let playlistCard = withSyncedPlaylistArtwork(value)
                NavigationLink {
                    BrowseView(itemID: value.ref, title: value.title)
                } label: {
                    cardLabel(playlistCard, large: large, round: section.layout == .gridRound, podcastShow: page.show)
                }
                .buttonStyle(.plain)
                .contextMenu { DuplicatePlaylistButton(ref: value.ref, controls: collectionControls) }
            } else {
                NavigationLink(value: Destination.entity(value.ref, title: value.title)) {
                    cardLabel(value, large: large, round: section.layout == .gridRound, podcastShow: page.show)
                }
                .buttonStyle(.plain)
                .contextMenu { cardCommands(value) }
            }
        } else if let item = value.playbackItem(podcastShow: page.show), value.actions.contains(.play) {
            Button {
                let activeSearch = destination == .search && page.kind == .search
                    && searchLookup != nil && loadedSearch == searchLookup
                if activeSearch { player.recordSearchSelection(item) }
                let source = activeSearch ? "search" : page.kind == .discover ? "discover" : nil
                Task {
                    do {
                        if ([.catalogAlbum, .album, .artist].contains(page.kind) && section.id == "tracks")
                            || ([.show, .podcastChartEpisode].contains(page.kind) && section.id == "episodes") {
                            try await player.play(
                                cards: section.cards, startingAt: index, title: page.title, podcastShow: page.show
                            )
                        } else {
                            try await player.playCollection([item], startingAt: 0, listeningSource: source)
                        }
                    } catch { actionFailure = error.localizedDescription }
                }
            } label: {
                cardLabel(value, large: large, round: section.layout == .gridRound, podcastShow: page.show)
            }
            .buttonStyle(.plain)
            .contextMenu {
                PlaybackRequestActions(item: item, actions: value.actions)
                PlayOnDeviceAction(item: item, selection: $remotePlaybackSelection)
                if model.capabilities.contains(.radio), value.actions.contains(.startRadio), item.radioRef != nil {
                    Button("Start Radio", systemImage: "dot.radiowaves.left.and.right") {
                        Task {
                            do { try await player.startRadio(from: item) }
                            catch { actionFailure = error.localizedDescription }
                        }
                    }
                }
                cardCommands(value)
            }
        } else {
            cardLabel(value, large: large, round: section.layout == .gridRound, podcastShow: page.show)
                .contextMenu { cardCommands(value) }
        }
    }

    private func withSyncedPlaylistArtwork(_ card: Card) -> Card {
        guard let collection = model.collection, let playlist = collection.playlist(ref: card.ref) else { return card }
        var card = card
        card.artwork = collection.playlistArtwork(playlist)
        return card
    }

    @ViewBuilder
    private func cardLabel(_ original: Card, large: Bool, round: Bool, podcastShow: ShowDetails?) -> some View {
        let card = withSyncedTrackMetadata(original)
        if large {
            MediaCard(
                title: card.title, subtitle: card.subtitle, round: round,
                note: card.note.map(StationMessages.text),
                detail: releaseDetail(card),
                badge: card.badges?.contains(.new) == true ? discoveryText("searchHome.badgeNew") : nil
            ) {
                MediaArtwork(path: card.artwork)
            }
        } else {
            let item = card.playbackItem(podcastShow: podcastShow)
            ArtworkMediaRow(
                title: card.title, subtitle: card.subtitle ?? "", artwork: card.artwork,
                duration: item?.durationSec, isDownloaded: item.map(offline.isAvailableOffline) ?? false
            )
        }
    }

    private func withSyncedTrackMetadata(_ card: Card) -> Card {
        guard let collection = model.collection,
              let file = collection.editableMusicFile(ref: card.playable?.ref ?? card.ref),
              file.metadataModifiedByUser == true else { return card }
        var card = card
        card.title = file.title
        card.subtitle = file.artist
        if file.artworkRevision != nil {
            card.artwork = collection.fileArtwork(file)
        }
        return card
    }

    private func releaseDetail(_ card: Card) -> String? {
        guard let value = card.date, value.count == 10,
              let date = try? Date.ISO8601FormatStyle().year().month().day().parse(value) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        var style = Date.FormatStyle(calendar: calendar, timeZone: .gmt).month(.abbreviated).day()
        if !calendar.isDate(date, equalTo: .now, toGranularity: .year) { style = style.year() }
        let recordType: String? = switch card.catalog?.recordType {
        case "single": StationMessages.shell("searchHome.recordTypeSingle")
        case "ep": StationMessages.shell("searchHome.recordTypeEp")
        default: nil
        }
        return [recordType, date.formatted(style)].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    private func cardCommands(_ card: Card) -> some View {
        if let item = card.playbackItem {
            TrackShareAction(item: item)
        }
        commandButtons(
            card.actions, ref: card.ref, title: card.title,
            keys: card.collectionKeys ?? card.playable?.collectionKeys ?? [], metadataRef: card.playable?.ref
        )
        if showsDiscover, model.canWriteLibrary {
            if card.actions.contains(.notInterested), let ref = card.feedbackRef {
                feedbackButton("trackActions.notInterested", symbol: "hand.thumbsdown", verb: .notInterested, ref: ref)
            }
            if card.actions.contains(.lessFromArtist), let ref = card.feedbackArtistRef {
                feedbackButton("trackActions.lessFromArtist", symbol: "person.crop.circle.badge.minus", verb: .lessFromArtist, ref: ref)
            }
        }
    }

    private func discoveryText(_ key: String) -> String {
        StationMessages.text(Message(catalogue: "main", key: key, params: [:]))
    }

    private func feedbackButton(_ key: String, symbol: String, verb: CommandVerb, ref: Ref) -> some View {
        Button {
            Task { await sendFeedback(verb, ref: ref) }
        } label: {
            Label(discoveryText(key), systemImage: symbol)
        }
        .disabled(discovery.feedbackBusy)
    }

    @ViewBuilder
    private var feedbackUndo: some View {
        if showsDiscover, model.canWriteLibrary, discovery.context == discoveryContext,
           discovery.failedCommand != nil || discovery.pendingUndo != nil {
            HStack {
                Text(discoveryText(discovery.failedCommand != nil ? "trackActions.feedbackFailed" : "trackActions.feedbackSaved"))
                    .font(.footnote)
                Spacer()
                if let command = discovery.failedCommand {
                    Button(StationMessages.shell("common.retry")) {
                        Task { await sendFeedback(command.verb, ref: command.ref) }
                    }
                    .disabled(discovery.feedbackBusy)
                    Button(StationMessages.shell("common.cancel"), systemImage: "xmark") {
                        discovery.failedCommand = nil
                    }
                    .labelStyle(.iconOnly)
                } else if let undo = discovery.pendingUndo {
                    Button(StationMessages.shell("common.undo")) {
                        Task { await sendFeedback(.undoDiscoveryFeedback, ref: undo) }
                    }
                    .disabled(discovery.feedbackBusy)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.regularMaterial)
        }
    }

    private func sendFeedback(_ verb: CommandVerb, ref: Ref) async {
        guard showsDiscover, model.canWriteLibrary, let context = discoveryContext, discovery.context == context,
              case let .paired(station) = model.phase else { return }
        func isCurrent() -> Bool {
            // Finishing while text search is active updates the same cached Discover visit.
            model.phase == .paired(station) && model.capabilities.contains(.discoveryPages)
                && model.canWriteLibrary && discovery.context == context
        }
        let command = DiscoveryPageState.Command(verb: verb, ref: ref)
        do {
            try await discovery.send(command, client: model.client, station: station, isCurrent: isCurrent)
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            discovery.failedCommand = command
        }
    }

    private func loadDiscovery(refresh: Bool) async {
        guard let context = discoveryContext, case let .paired(station) = model.phase else { return }
        await discovery.load(context, client: model.client, station: station, refresh: refresh) {
            discoveryContext == context
        }
    }

    @ViewBuilder
    private func commandButtons(
        _ actions: [Action], ref: Ref, title: String, keys: [String], metadataRef: Ref? = nil
    ) -> some View {
        CollectionActionButtons(
            ref: ref, title: title, actions: actions, controls: collectionControls, keys: keys, metadataRef: metadataRef
        )
        if model.capabilities.contains(.podcasts), model.canWriteLibrary {
            if actions.contains(.subscribe) {
                commandButton(StationMessages.main("podcasts.subscribe"), symbol: "plus", verb: .subscribe, ref: ref)
            } else if actions.contains(.unsubscribe) {
                commandButton(StationMessages.main("podcastShow.unsubscribe"), symbol: "minus", verb: .unsubscribe, ref: ref)
            }
        }
        if model.capabilities.contains(.downloads), actions.contains(.download) {
            Button {
                download(ref, title: title)
            } label: {
                Label("Download to station", systemImage: "arrow.down.circle")
            }
            .disabled(downloads.isPending(ref))
        }
    }

    private func commandButton(
        _ title: String, symbol: String, verb: CommandVerb, ref: Ref
    ) -> some View {
        Button {
            Task {
                guard pendingCommands.insert(ref).inserted else { return }
                defer { pendingCommands.remove(ref) }
                do {
                    let result = try await model.changePodcastSubscription(verb, ref: ref)
                    if destination != .podcasts, result.status == .done || result.status == .unchanged {
                        await load()
                    }
                } catch is CancellationError {
                    return
                } catch {
                    actionFailure = error.localizedDescription
                }
            }
        } label: {
            Label(title, systemImage: symbol)
        }
        .disabled(pendingCommands.contains(ref))
    }

    private var downloadContext: DownloadContext {
        let account: String? = if case let .compatible(session) = model.stationSession {
            session.account?.id
        } else {
            nil
        }
        return DownloadContext(pairing: model.pairingGeneration, account: account,
                               destination: destination, search: searchLookup, category: searchCategory, shelf: expandedShelf)
    }

    private func remotePlaybackBinding(for shelf: DiscoveryShelf?) -> Binding<PlayOnDeviceSelection?> {
        Binding(
            get: { expandedShelf == shelf ? remotePlaybackSelection : nil },
            set: { if expandedShelf == shelf { remotePlaybackSelection = $0 } }
        )
    }

    private func downloadPresentation(for shelf: DiscoveryShelf?) -> CatalogDownloadPresentation {
        let context = downloadContext
        let isCurrent = { downloadContext == context && context.shelf == shelf }
        return CatalogDownloadPresentation(
            review: Binding(
                get: { isCurrent() ? downloads.review : nil },
                set: { if isCurrent(), $0 == nil { downloads.review = nil } }
            ),
            select: { review, candidate in
                guard isCurrent(), downloads.review?.id == review.id else { return }
                downloads.review = nil
                download(review.ref, title: review.title, selection: candidate.selection)
            },
            disappear: { if isCurrent() { downloads.clear() } }
        )
    }

    private func download(_ ref: Ref, title: String, selection: String? = nil) {
        guard case let .paired(station) = model.phase else { return }
        let context = downloadContext
        downloads.request(ref, title: title, selection: selection, client: model.client, station: station) {
            downloadContext == context && model.phase == .paired(station)
        } onError: {
            actionFailure = $0
        }
    }

    private func load(debounced: Bool = false, refresh: Bool = false) async {
        let lookup = searchLookup
        let currentRequest = UUID()
        requestID = currentRequest
        if destination == .search, loadedSearch != lookup {
            page = nil
            loadedSearch = nil
        }
        failure = nil
        guard destination != .search || lookup != nil else {
            loading = false
            return
        }
        loading = true
        defer { if requestID == currentRequest { loading = false } }
        do {
            let response: Page
            switch destination {
            case .podcasts:
                return
            case .home:
                response = try await model.client.homePage()
            case .search:
                guard let lookup else { return }
                if debounced, lookup.mode != .youtube { try await Task.sleep(for: .milliseconds(300)) }
                response = try await model.client.searchPage(lookup.term, mode: lookup.mode)
            case let .entity(ref, _):
                response = try await model.client.page(ref: ref, refresh: refresh)
            }
            guard !Task.isCancelled, requestID == currentRequest, lookup == searchLookup else { return }
            page = response
            if destination == .search { loadedSearch = lookup }
        } catch {
            guard !Task.isCancelled, requestID == currentRequest, lookup == searchLookup else { return }
            failure = error.localizedDescription
            if destination == .search { loadedSearch = lookup }
        }
    }

    private func loadNextPage() async {
        guard !nextPageLoading, let initial = page, let ref = initial.ref, let cursor = initial.cursor else { return }
        nextPageLoading = true
        defer { nextPageLoading = false }
        do {
            let next = try await model.client.page(ref: ref, cursor: cursor)
            guard page == initial else { return }
            page = initial.appending(next)
        } catch {
            actionFailure = error.localizedDescription
        }
    }
}
