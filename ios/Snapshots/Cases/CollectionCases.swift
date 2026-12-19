import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
@testable import Soundsible

/// Snapshot cases owned by the wave-3 collection slice. Fixtures for them go in
/// `Snapshots/Fixtures/collection/`.
extension SnapshotCatalog {
    @MainActor
    static let collection: [SnapshotCase] = [
        SnapshotCase(name: "library-hub") { AnyView(LibraryHubCase().soundsibleTheme()) },
        SnapshotCase(name: "collection-songs") { AnyView(SongsCollectionCase().soundsibleTheme()) },
        SnapshotCase(name: "collection-albums") { AnyView(AlbumsGridCase().soundsibleTheme()) },
        SnapshotCase(name: "entity-album") { AnyView(EntityPageCase(fixture: "collection-page-album", title: "Kind of Blue").soundsibleTheme()) },
        SnapshotCase(name: "entity-artist") { AnyView(EntityPageCase(fixture: "collection-page-artist", title: "Miles Davis").soundsibleTheme()) },
        SnapshotCase(name: "collection-favourites-empty") { AnyView(EmptyFavouritesCase().soundsibleTheme()) },
    ]
}

private enum CollectionFixtures {
    static func decode<T: Decodable>(_ name: String, as type: T.Type = T.self) -> T? {
        guard let url = Bundle(for: SnapshotTests.self).url(forResource: name, withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

private struct LibraryHubCase: View {
    private let entries: [LibraryHubEntry] = [
        ("all-tracks", StationMessages.main("library.songs")),
        ("albums", StationMessages.main("library.albums")),
        ("artists", StationMessages.main("library.artists")),
        ("playlists", StationMessages.main("library.playlists")),
        ("favourites", StationMessages.shell("nav.favourites")),
        ("bookmarks", StationMessages.main("savedEntities.title")),
        ("podcasts", StationMessages.main("library.podcasts")),
        ("offline", StationMessages.main("library.downloads")),
    ].map { id, title in
        LibraryHubEntry(id: id, title: title, route: .collection(CollectionSection(rawValue: id), title: title))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LibraryHubList(entries: entries).padding(.vertical, 12)
            }
            .soundsibleCanvas()
            .navigationTitle(StationMessages.shell("nav.library"))
            .navigationBarTitleDisplayMode(.large)
        }
    }
}

private struct SongsCollectionCase: View {
    private let design = DesignAppearance()

    var body: some View {
        let items = (try? Fixtures.tracks()) ?? []
        NavigationStack {
            List {
                ActionBar {
                    ActionButton(StationMessages.shell("common.play"), systemImage: "play.fill", tone: .primary) {}
                    ActionButton(StationMessages.shell("nowPlaying.shuffle"), systemImage: "shuffle") {}
                    ActionButton(StationMessages.native("nav.dj"), systemImage: "wand.and.stars") {}
                }
                .libraryListRow()
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    SongRowView(item: item, isPlaying: index == 1, isDownloaded: index % 2 == 0, onTap: {}) {
                        Button("Play next") {}
                    }
                    .libraryListRow()
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .soundsibleCanvas()
            .navigationTitle(StationMessages.main("library.songs"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { IconView(.sort, size: design.density.iconMd) }
            }
        }
    }
}

private struct AlbumsGridCase: View {
    private let design = DesignAppearance()

    var body: some View {
        let items: [PlayableItem] = CollectionFixtures.decode("collection-albums") ?? []
        let rows = BrowseCollectionFilter.rows(items, filter: .albums, text: "")
        NavigationStack {
            ScrollView {
                LibraryBrowseGrid(
                    rows: rows, round: false,
                    destination: { Route.collection(CollectionSection(rawValue: $0.id), title: $0.title) },
                    title: { $0.title }
                )
                .padding(.vertical, 12)
            }
            .soundsibleCanvas()
            .navigationTitle(StationMessages.main("library.albums"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { IconView(.sort, size: design.density.iconMd) }
            }
        }
    }
}

/// An entity page built from the same design-system pieces `PageRenderer`
/// draws it with, fed by a fixture page rather than the station.
private struct EntityPageCase: View {
    let fixture: String
    let title: String

    var body: some View {
        let page: Page? = CollectionFixtures.decode(fixture)
        NavigationStack {
            ScrollView {
                if let page {
                    PageView(
                        page: page,
                        message: { StationMessages.text($0) },
                        moreLabel: StationMessages.shell("common.more"),
                        lessLabel: StationMessages.shell("savedEntities.showLess")
                    ) { path in
                        MediaArtwork(path: path, tier: .hero, seed: page.title)
                    } content: { section, index, presentation in
                        card(section.cards[index], presentation)
                    } headerActions: { _ in
                        ActionButton(StationMessages.shell("common.play"), systemImage: "play.fill", tone: .primary) {}
                        ActionButton(StationMessages.shell("nowPlaying.shuffle"), systemImage: "shuffle") {}
                        BookmarkButton(isBookmarked: false, label: StationMessages.main("savedEntities.title")) {}
                    }
                    .padding(.vertical, 12)
                }
            }
            .soundsibleCanvas()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder
    private func card(_ card: Card, _ presentation: PageCardPresentation) -> some View {
        switch presentation {
        case let .card(round):
            MediaCard(title: card.title, subtitle: card.subtitle, round: round, detail: card.date) {
                MediaArtwork(path: card.artwork, tier: .card, seed: card.title)
            }
        case let .row(round):
            ArtworkMediaRow(
                title: card.title,
                subtitle: card.subtitle ?? "",
                artwork: card.artwork,
                isRound: round,
                index: card.index,
                duration: card.playable?.duration.map { Int($0) },
                isDownloaded: card.badges?.contains(.inLibrary) == true && card.index == 3
            )
        }
    }
}

private struct EmptyFavouritesCase: View {
    var body: some View {
        NavigationStack {
            ScrollView {
                LibraryEmptyView(icon: .heart, title: StationMessages.main("favourites.empty"))
                    .padding(.top, 80)
            }
            .soundsibleCanvas()
            .navigationTitle(StationMessages.shell("nav.favourites"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
