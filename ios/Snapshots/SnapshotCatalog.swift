import SoundsibleCore
import SoundsibleDesign
import SwiftUI
@testable import Soundsible

/// Every view that is rendered in CI, in dark and light. Primitive cases are
/// in `primitives`; each feature slice appends to its own list in
/// `Snapshots/Cases/`. Fixtures live in `Snapshots/Fixtures/`.
struct SnapshotCase {
    let name: String
    let view: @MainActor () -> AnyView
}

enum SnapshotCatalog {
    @MainActor
    static var all: [SnapshotCase] {
        primitives + shell + player + browse + collection + settings
    }

    @MainActor
    static let primitives: [SnapshotCase] = [
        SnapshotCase(name: "song-rows") { AnyView(SongRows()) },
        SnapshotCase(name: "media-rows") { AnyView(MediaRows()) },
        SnapshotCase(name: "rail-cards") { AnyView(RailCards()) },
        SnapshotCase(name: "entity-hero") { AnyView(HeroPage()) },
        SnapshotCase(name: "notices-tags") { AnyView(NoticesAndTags()) },
        SnapshotCase(name: "design-gallery") { AnyView(DesignGallery().soundsibleTheme()) },
    ]
}

enum Fixtures {
    static func tracks() throws -> [PlayableItem] {
        guard let url = Bundle(for: SnapshotTests.self).url(forResource: "tracks", withExtension: "json") else {
            throw SnapshotError.missingFixture("tracks.json")
        }
        return try JSONDecoder().decode([PlayableItem].self, from: Data(contentsOf: url))
    }
}

private func cover(_ hue: Double) -> some View {
    LinearGradient(
        colors: [Color(hue: hue, saturation: 0.55, brightness: 0.75), Color(hue: hue + 0.08, saturation: 0.7, brightness: 0.35)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
}

/// The app's own `SongRowView`, decoded from the fixture.
private struct SongRows: View {
    var body: some View {
        let items = (try? Fixtures.tracks()) ?? []
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                SongRowView(
                    item: item,
                    index: index + 1,
                    showArtwork: false,
                    isPlaying: index == 1,
                    isDownloaded: index % 2 == 0,
                    onTap: {}
                ) {
                    Button("Play next") {}
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }
        }
        .padding(.top, 60)
    }
}

private struct MediaRows: View {
    var body: some View {
        let items = (try? Fixtures.tracks()) ?? []
        VStack(spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                MediaRow(
                    title: item.title,
                    subtitle: item.subtitle,
                    duration: item.durationSec,
                    isDownloaded: index == 0,
                    isPlaying: index == 2,
                    isDimmed: index == 4,
                    offlineLabel: "Downloaded",
                    leading: { cover(Double(index) * 0.17).frame(width: 48, height: 48).clipShape(.rect(cornerRadius: 6)) },
                    trailing: { EmptyView() }
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }
        }
        .padding(.top, 60)
    }
}

private struct RailCards: View {
    var body: some View {
        let items = (try? Fixtures.tracks()) ?? []
        VStack(alignment: .leading, spacing: 24) {
            SectionView(title: "Recently played", note: nil) {
                Rail(items, id: \.id) { item in
                    MediaCard(title: item.album, subtitle: item.artist) { cover(Double(item.id.hashValue % 10) / 10) }
                        .frame(width: 140)
                }
            }
            SectionView(title: "Artists", note: nil) {
                Rail(items, id: \.id) { item in
                    MediaCard(title: item.artist, subtitle: nil, round: true) { cover(0.55) }
                        .frame(width: 120)
                }
            }
        }
        .padding(.top, 60)
    }
}

private struct HeroPage: View {
    var body: some View {
        ScrollView {
            EntityHero(
                kind: "Album",
                title: "Kind of Blue",
                subtitle: "Miles Davis",
                meta: ["1959", "5 tracks", "45 min"],
                description: "Recorded in two sessions in 1959, a landmark of modal jazz.",
                moreLabel: "More",
                lessLabel: "Less",
                artwork: { cover(0.6) },
                actions: { Button("Play") {}.buttonStyle(.borderedProminent) },
                accessory: { EmptyView() }
            )
            .padding(16)
        }
    }
}

private struct NoticesAndTags: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            NoticeBanner(tone: .info, title: "Syncing", message: "Updating your library from the engine.")
            NoticeBanner(tone: .warning, title: "Offline", message: "Showing downloaded music only.")
            NoticeBanner(tone: .danger, message: "Could not reach the engine.")
            HStack {
                StatusTag("Neutral", tone: .neutral)
                StatusTag("Accent", tone: .accent, filled: true)
                StatusTag("OK", tone: .success)
                StatusTag("Warn", tone: .warning)
            }
        }
        .padding(16)
        .padding(.top, 60)
    }
}
