import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
import UIKit

struct ContentPageScreen: View {
    enum Destination: Hashable {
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
        .refreshable { await load() }
        .reservesMiniPlayerSpace()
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
        case .search: "Search"
        case let .entity(_, fallback): page?.title ?? fallback
        }
    }

    private var results: some View {
        ScrollView {
            if let page, page.sections.contains(where: { !$0.cards.isEmpty }) || page.header != nil {
                PageView(page: page, message: StationMessages.text) { path in
                    PageArtwork(path: path)
                } content: { section, index, large in
                    card(section, index: index, large: large)
                } headerActions: { _ in
                    EmptyView()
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
                    "Could not load content", systemImage: "wifi.exclamationmark",
                    description: Text(failure)
                )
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
            NavigationLink(value: Destination.entity(value.ref, title: value.title)) {
                cardLabel(value, large: large, round: section.layout == .gridRound)
            }
            .buttonStyle(.plain)
        } else if value.playable != nil, value.actions.contains(.play) {
            Button {
                Task {
                    do { try await player.play(cards: section.cards, startingAt: index) }
                    catch { actionFailure = error.localizedDescription }
                }
            } label: {
                cardLabel(value, large: large, round: section.layout == .gridRound)
            }
            .buttonStyle(.plain)
        } else {
            cardLabel(value, large: large, round: section.layout == .gridRound)
        }
    }

    @ViewBuilder
    private func cardLabel(_ card: Card, large: Bool, round: Bool) -> some View {
        if large {
            VStack(alignment: .leading, spacing: 6) {
                PageArtwork(path: card.artwork)
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: round ? 500 : 10))
                Text(card.title).font(.subheadline.weight(.medium)).lineLimit(2)
                if let subtitle = card.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            let item = card.playbackItem
            HStack(spacing: 12) {
                PageArtwork(path: card.artwork)
                    .frame(width: 40, height: 40)
                    .clipShape(.rect(cornerRadius: 5))
                MediaRow(
                    title: card.title, subtitle: card.subtitle ?? "", duration: item?.durationSec,
                    isDownloaded: item.map(offline.isAvailableOffline) ?? false
                )
            }
            .contentShape(Rectangle())
        }
    }

    private func load(debounced: Bool = false) async {
        let term = searchTerm
        if destination == .search {
            page = nil
        }
        failure = nil
        guard destination != .search || term.count >= 2 else {
            loading = false
            return
        }
        loading = true
        defer { if !Task.isCancelled, term == searchTerm { loading = false } }
        do {
            let response: Page
            switch destination {
            case .search:
                if debounced { try await Task.sleep(for: .milliseconds(300)) }
                response = try await model.client.searchPage(term)
            case let .entity(ref, _):
                response = try await model.client.page(ref: ref)
            }
            guard !Task.isCancelled, term == searchTerm else { return }
            page = response
        } catch {
            guard !Task.isCancelled, term == searchTerm else { return }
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

private struct PageArtwork: View {
    let path: MediaPath?
    @Environment(PlayerModel.self) private var player
    @State private var image: UIImage?

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "music.note").foregroundStyle(.secondary)
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .task(id: path) {
                image = nil
                let result = await player.contentArtwork(path)
                guard !Task.isCancelled else { return }
                image = result
            }
    }
}
