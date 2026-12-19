import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// The row geometry every Library list shares: the page gutter, no separators
/// and the canvas showing through.
struct LibraryListRowStyle: ViewModifier {
    private let design = DesignAppearance()

    func body(content: Content) -> some View {
        content
            .listRowInsets(EdgeInsets(
                top: design.density.space2xs, leading: design.density.gutter,
                bottom: design.density.space2xs, trailing: design.density.gutter
            ))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

extension View {
    func libraryListRow() -> some View {
        modifier(LibraryListRowStyle())
    }
}

/// The Library hub: one row per destination.
struct LibraryHubList: View {
    let entries: [LibraryHubEntry]
    private let design = DesignAppearance()

    var body: some View {
        LazyVStack(spacing: design.density.listGap) {
            ForEach(entries) { entry in
                NavigationLink(value: entry.route) {
                    MediaRow(
                        title: entry.title,
                        leading: {
                            LibraryHubGlyphView(glyph: entry.glyph, size: design.density.iconMd)
                                .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                                .frame(width: design.density.coverSm, height: design.density.coverSm)
                                .background(design.palette.bgRaised.swiftUIColor, in: .rect(cornerRadius: DesignTokens.radiusSm))
                                .overlay {
                                    RoundedRectangle(cornerRadius: DesignTokens.radiusSm)
                                        .stroke(design.palette.hairlineSoft.swiftUIColor, lineWidth: 1)
                                }
                        },
                        trailing: {
                            IconView(.chevronRight, size: design.density.iconSm)
                                .foregroundStyle(design.palette.inkTertiary.swiftUIColor)
                        }
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, design.density.gutter)
    }
}

/// Albums and artists as the web shows them: a grid of cards.
struct LibraryBrowseGrid: View {
    let rows: [BrowseCollectionFilter.Row]
    let round: Bool
    let destination: (PlayableItem) -> Route
    let title: (PlayableItem) -> String
    private let design = DesignAppearance()

    var body: some View {
        BrowseGrid(rows, id: \.id) { row in
            NavigationLink(value: destination(row.item)) {
                MediaCard(title: title(row.item), subtitle: row.item.subtitle, round: round) {
                    MediaArtwork(path: row.item.artworkURL, tier: .card, seed: row.item.title)
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, design.density.gutter)
    }
}

/// What a collection says when it has nothing to list.
struct LibraryEmptyView: View {
    let icon: SoundsibleIcon
    let title: String
    var message: String?

    var body: some View {
        EmptyState(icon: icon, title: title, message: message)
    }
}

extension LibraryModel {
    /// The empty state that tells the truth about why the list is empty.
    func emptyContent(locale: Locale) -> (icon: SoundsibleIcon, title: String, message: String?) {
        let id = activeID
        if !filterText.isEmpty || (isAlbums && activeAlbumFilter != .none) {
            return (.search, StationMessages.main("library.noCollectionMatches"), nil)
        }
        if id == CollectionSection.bookmarks.rawValue {
            return (.pin, StationMessages.main("savedEntities.title"), StationMessages.main("savedEntities.empty"))
        }
        if id == CollectionSection.playlists.rawValue {
            return (.playlist, StationMessages.main("playlists.empty"), nil)
        }
        if id?.hasPrefix("playlist:") == true {
            return (.playlist, StationMessages.main("playlistDetail.empty"), nil)
        }
        if id == CollectionSection.offline.rawValue {
            return (.download, StationMessages.main("library.filterDownloaded"), nil)
        }
        if id == CollectionSection.favourites.rawValue {
            return (.heart, StationMessages.main("favourites.empty"), nil)
        }
        if isAlbums { return (.album, StationMessages.main("library.emptyAlbums"), nil) }
        if id == CollectionSection.artists.rawValue { return (.artist, StationMessages.main("library.emptyArtists"), nil) }
        return (.queueList, StationMessages.main("library.emptyLibrary"), nil)
    }

    var showsGrid: Bool { isAlbums || activeID == CollectionSection.artists.rawValue }
}
