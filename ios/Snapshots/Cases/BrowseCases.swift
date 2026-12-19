import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
@testable import Soundsible

/// Snapshot cases owned by the wave-3 browse slice. Fixtures for them go in
/// `Snapshots/Fixtures/browse/`.
extension SnapshotCatalog {
    @MainActor
    static let browse: [SnapshotCase] = [
        SnapshotCase(name: "home-loaded") { AnyView(BrowseSnapshot.homeLoaded()) },
        SnapshotCase(name: "home-loading") { AnyView(BrowseSnapshot.homeLoading()) },
        SnapshotCase(name: "search-idle") { AnyView(BrowseSnapshot.searchIdle()) },
        SnapshotCase(name: "search-results") { AnyView(BrowseSnapshot.searchResults()) },
        SnapshotCase(name: "podcasts") { AnyView(BrowseSnapshot.podcasts()) },
    ]
}

private struct BrowseFixture: Decodable {
    struct Resume: Decodable {
        let device: String
        let title: String
        let artist: String
    }

    struct Card: Decodable {
        let title: String
        let subtitle: String?
        let hue: Double
        let duration: Int?
    }

    struct Section: Decodable {
        let title: String
        let layout: String
        let cards: [Card]
    }

    let resume: Resume
    let home: [Section]
    let discover: [Section]
    let results: [Section]
    let podcasts: [Section]

    static func load() -> BrowseFixture {
        guard let url = Bundle(for: SnapshotTests.self).url(forResource: "browse", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let fixture = try? JSONDecoder().decode(BrowseFixture.self, from: data) else {
            fatalError("browse.json is missing from the snapshot bundle")
        }
        return fixture
    }
}

@MainActor
private enum BrowseSnapshot {
    static let fixture = BrowseFixture.load()

    static func cover(_ hue: Double) -> some View {
        LinearGradient(
            colors: [Color(hue: hue, saturation: 0.55, brightness: 0.75), Color(hue: hue + 0.08, saturation: 0.7, brightness: 0.35)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
    }

    static var shortcuts: [HomeShortcut] {
        [
            HomeShortcut(id: "songs", glyph: .songs, title: "Songs", route: .collection(.allTracks, title: "Songs")),
            HomeShortcut(id: "albums", glyph: .icon(.album), title: "Albums", route: .collection(.albums, title: "Albums")),
            HomeShortcut(id: "artists", glyph: .icon(.artist), title: "Artists", route: .collection(.artists, title: "Artists")),
            HomeShortcut(id: "fav", glyph: .icon(.heart), title: "Favourites", route: .collection(.favourites, title: "Favourites")),
            HomeShortcut(id: "playlists", glyph: .icon(.playlist), title: "Playlists", route: .collection(.playlists, title: "Playlists")),
            HomeShortcut(id: "podcasts", glyph: .podcasts, title: "Podcasts", route: .destination(.podcasts)),
            HomeShortcut(id: "dl", glyph: .icon(.download), title: "Downloaded", count: 42, route: .collection(.offline, title: "Downloaded")),
        ]
    }

    /// A tab root: large title, scrolling content, optional search field.
    static func screen<Content: View>(
        _ title: String,
        search: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    content()
                }
                .padding(.vertical, 12)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.large)
            .modifier(OptionalSearch(prompt: search))
            .soundsibleCanvas()
        }
        .soundsibleTheme()
    }

    static func homeLoaded() -> some View {
        screen("Home") {
            ResumeBannerView(
                deviceName: fixture.resume.device,
                trackTitle: fixture.resume.title,
                artist: fixture.resume.artist,
                onResume: {},
                onDismiss: {}
            )
            .padding(.horizontal, 16)
            HomeShortcutsSection(title: "Library", shortcuts: shortcuts, seeAll: .destination(.library))
            sections(fixture.home)
        }
    }

    static func homeLoading() -> some View {
        screen("Home") {
            HomeShortcutsSection(title: "Library", shortcuts: shortcuts, seeAll: .destination(.library))
            PageSkeletonPlaceholder(layouts: [.rail(count: 4), .rows(count: 4)])
        }
    }

    static func searchIdle() -> some View {
        let chips = [ChipOption<String?>(value: nil, label: "All")]
            + fixture.discover.map { ChipOption<String?>(value: $0.title, label: $0.title, count: $0.cards.count) }
        return screen("Search", search: "Songs, artists, albums") {
            ChipGroup(label: "Discover", options: chips, selection: .constant(nil), axis: .horizontal)
            sections(fixture.discover)
        }
    }

    static func searchResults() -> some View {
        screen("Search", search: "Songs, artists, albums") {
            MusicSearchCategoryPicker(selection: .constant(.all))
            sections(fixture.results)
        }
    }

    static func podcasts() -> some View {
        screen("Podcasts", search: "Search podcasts") {
            PodcastFilters(
                details: PodcastsDetails(
                    country: "es",
                    countries: ["es", "us", "gb"],
                    genres: [PodcastGenre(id: "1", name: "Music")],
                    unavailable: []
                ),
                genres: [PodcastGenre(id: "1", name: "Music")],
                showsGenres: true,
                country: .constant("es"),
                genre: .constant(nil)
            )
            sections(fixture.podcasts)
        }
    }

    @ViewBuilder
    static func sections(_ sections: [BrowseFixture.Section]) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                SectionView(title: section.title) {
                    switch section.layout {
                    case "rows":
                        VStack(spacing: 8) {
                            ForEach(Array(section.cards.enumerated()), id: \.offset) { _, card in
                                MediaRow(
                                    title: card.title,
                                    subtitle: card.subtitle ?? "",
                                    duration: card.duration,
                                    offlineLabel: "Downloaded",
                                    leading: { cover(card.hue).frame(width: 48, height: 48).clipShape(.rect(cornerRadius: 6)) },
                                    trailing: { EmptyView() }
                                )
                            }
                        }
                    default:
                        let round = section.layout == "round"
                        Rail(Array(section.cards.indices), id: \.self) { index in
                            let card = section.cards[index]
                            MediaCard(title: card.title, subtitle: card.subtitle, round: round) { cover(card.hue) }
                                .frame(width: round ? 120 : 140)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
    }
}

private struct OptionalSearch: ViewModifier {
    let prompt: String?

    func body(content: Content) -> some View {
        if let prompt {
            content.searchable(text: .constant(""), placement: .navigationBarDrawer(displayMode: .always), prompt: Text(prompt))
        } else {
            content
        }
    }
}
