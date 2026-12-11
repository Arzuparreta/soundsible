import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct ContentPageScreen: View {
    enum Destination: Hashable {
        case home
        case search
        case entity(Ref, title: String)
    }

    let destination: Destination

    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @Environment(OfflineStore.self) private var offline
    @State private var query = ""
    @State private var page: Page?
    @State private var failure: String?
    @State private var actionFailure: String?
    @State private var loading = false
    @State private var nextPageLoading = false
    @State private var requestID = UUID()
    @State private var collectionControls = CollectionControls()
    @State private var pendingCommands: Set<Ref> = []

    var body: some View {
        Group {
            if destination == .search {
                results.searchable(text: $query, prompt: "Songs, artists, albums")
            } else {
                results
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: searchTerm) { await load(debounced: destination == .search) }
        .refreshable {
            await load()
            await model.refreshCollection()
        }
        .collectionPresentation(collectionControls)
        .alert("Could not complete the action", isPresented: Binding(
            get: { actionFailure != nil },
            set: { if !$0 { actionFailure = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionFailure ?? "")
        }
    }

    private var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var title: String {
        switch destination {
        case .home: StationMessages.shell("nav.home")
        case .search: "Search"
        case let .entity(_, fallback): page?.title ?? fallback
        }
    }

    private var results: some View {
        ScrollView {
            if let page, page.sections.contains(where: { !$0.cards.isEmpty }) || page.header != nil {
                PageView(page: page, message: StationMessages.text) { path in
                    MediaArtwork(path: path)
                } content: { section, index, large in
                    card(section, index: index, large: large)
                } headerActions: { header in
                    if let ref = page.ref {
                        commandButtons(header.actions, ref: ref, title: header.title, keys: header.collectionKeys ?? [])
                    }
                }
                if page.partial {
                    Label("Some results are unavailable", systemImage: "exclamationmark.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if page.cursor != nil {
                    Button("Load more") { Task { await loadNextPage() } }
                        .disabled(nextPageLoading)
                        .padding()
                }
            } else if loading {
                ProgressView().padding()
            } else if let failure {
                ContentUnavailableView(
                    StationMessages.shell("common.loadFailed"), systemImage: "wifi.exclamationmark",
                    description: Text(failure)
                )
                Button(StationMessages.shell("common.retry")) { Task { await load() } }
            } else if destination == .search, searchTerm.count >= 2 {
                ContentUnavailableView.search(text: searchTerm)
            }
        }
        .padding(.top, 12)
    }

    @ViewBuilder
    private func card(_ section: PageSection, index: Int, large: Bool) -> some View {
        let value = section.cards[index]
        if value.actions.contains(.open) {
            if value.ref.hasPrefix("playlist:") {
                NavigationLink {
                    BrowseView(itemID: value.ref, title: value.title)
                } label: {
                    cardLabel(value, large: large, round: section.layout == .gridRound)
                }
                .buttonStyle(.plain)
            } else {
                NavigationLink(value: Destination.entity(value.ref, title: value.title)) {
                    cardLabel(value, large: large, round: section.layout == .gridRound)
                }
                .buttonStyle(.plain)
                .contextMenu { cardCommands(value) }
            }
        } else if let item = value.playbackItem, value.actions.contains(.play) {
            Button {
                Task {
                    do {
                        if ([.catalogAlbum, .album, .artist].contains(page?.kind) && section.id == "tracks")
                            || (page?.kind == .show && section.id == "episodes") {
                            try await player.play(cards: section.cards, startingAt: index, title: page?.title)
                        } else {
                            try await player.playCollection([item], startingAt: 0)
                        }
                    } catch { actionFailure = error.localizedDescription }
                }
            } label: {
                cardLabel(value, large: large, round: section.layout == .gridRound)
            }
            .buttonStyle(.plain)
            .contextMenu {
                PlaybackRequestActions(item: item, actions: value.actions)
                if model.capabilities.contains(.radio), value.actions.contains(.startRadio),
                   let seed = value.playbackItem, seed.radioRef != nil {
                    Button("Start Radio", systemImage: "dot.radiowaves.left.and.right") {
                        Task {
                            do { try await player.startRadio(from: seed) }
                            catch { actionFailure = error.localizedDescription }
                        }
                    }
                }
                cardCommands(value)
            }
        } else {
            cardLabel(value, large: large, round: section.layout == .gridRound)
                .contextMenu { cardCommands(value) }
        }
    }

    @ViewBuilder
    private func cardLabel(_ card: Card, large: Bool, round: Bool) -> some View {
        if large {
            MediaCard(title: card.title, subtitle: card.subtitle, round: round) {
                MediaArtwork(path: card.artwork)
            }
        } else {
            let item = card.playbackItem
            ArtworkMediaRow(
                title: card.title, subtitle: card.subtitle ?? "", artwork: card.artwork,
                duration: item?.durationSec, isDownloaded: item.map(offline.isAvailableOffline) ?? false
            )
        }
    }

    private func cardCommands(_ card: Card) -> some View {
        commandButtons(
            card.actions, ref: card.ref, title: card.title,
            keys: card.collectionKeys ?? card.playable?.collectionKeys ?? []
        )
    }

    @ViewBuilder
    private func commandButtons(_ actions: [Action], ref: Ref, title: String, keys: [String]) -> some View {
        CollectionActionButtons(ref: ref, title: title, actions: actions, controls: collectionControls, keys: keys)
        if model.capabilities.contains(.podcasts), model.canWriteLibrary {
            if actions.contains(.subscribe) {
                commandButton("Follow show", symbol: "plus", verb: .subscribe, ref: ref)
            } else if actions.contains(.unsubscribe) {
                commandButton("Unfollow show", symbol: "minus", verb: .unsubscribe, ref: ref)
            }
        }
        if model.capabilities.contains(.downloads), actions.contains(.download) {
            commandButton("Download to station", symbol: "arrow.down.circle", verb: .download, ref: ref)
        }
    }

    private func commandButton(
        _ title: LocalizedStringKey, symbol: String, verb: CommandVerb, ref: Ref
    ) -> some View {
        Button {
            Task {
                guard pendingCommands.insert(ref).inserted else { return }
                defer { pendingCommands.remove(ref) }
                do {
                    let result = try await model.client.sendCommand(verb, CommandRequest(ref: ref))
                    if result.status == .needsReview {
                        actionFailure = "The station needs you to choose a recording."
                    }
                    if verb == .subscribe || verb == .unsubscribe {
                        await load()
                    }
                } catch {
                    actionFailure = error.localizedDescription
                }
            }
        } label: {
            Label(title, systemImage: symbol)
        }
        .disabled(pendingCommands.contains(ref))
    }

    private func load(debounced: Bool = false) async {
        let term = searchTerm
        let currentRequest = UUID()
        requestID = currentRequest
        if destination == .search {
            page = nil
        }
        failure = nil
        guard destination != .search || term.count >= 2 else {
            loading = false
            return
        }
        loading = true
        defer { if requestID == currentRequest { loading = false } }
        do {
            let response: Page
            switch destination {
            case .home:
                response = try await model.client.homePage()
            case .search:
                if debounced { try await Task.sleep(for: .milliseconds(300)) }
                response = try await model.client.searchPage(term)
            case let .entity(ref, _):
                response = try await model.client.page(ref: ref)
            }
            guard !Task.isCancelled, requestID == currentRequest, term == searchTerm else { return }
            page = response
        } catch {
            guard !Task.isCancelled, requestID == currentRequest, term == searchTerm else { return }
            failure = error.localizedDescription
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
