import Foundation
import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign

/// A destination the tab bar can hold. The cases mirror the web's selectable
/// bottom-navigation destinations (`ui_web/src/main/components/primaryNavigation.tsx`),
/// with Library standing in for the web's Home-as-library. Discover is Search's
/// idle state and DJ is a Now Playing mode, so neither is a destination.
enum AppTabID: String, CaseIterable, Codable, Identifiable, Sendable {
    case home
    case library
    case search
    case podcasts
    case live
    case playlists
    case favourites
    case songs
    case albums
    case artists
    case bookmarks
    case downloads
    case settings

    var id: String { rawValue }

    static let defaultPrimaryTabs: [AppTabID] = TabBarPolicy.defaults
}

/// The glyph a destination wears in the tab bar: the web's product icon where
/// the web set has one, an SF Symbol otherwise.
enum TabGlyph: Equatable {
    case product(SoundsibleIcon)
    case system(String)
}

extension AppTabID {
    var title: String {
        switch self {
        case .home: StationMessages.shell("nav.home")
        case .library: StationMessages.shell("nav.library")
        case .search: StationMessages.shell("nav.search")
        case .settings: StationMessages.shell("nav.settings")
        case .favourites: StationMessages.shell("nav.favourites")
        case .podcasts: StationMessages.main("nav.podcasts")
        case .live: StationMessages.main("nav.live")
        case .playlists: StationMessages.main("nav.playlists")
        case .songs: StationMessages.main("library.songs")
        case .albums: StationMessages.main("library.albums")
        case .artists: StationMessages.main("library.artists")
        case .bookmarks: StationMessages.main("savedEntities.title")
        case .downloads: StationMessages.native("nav.downloads")
        }
    }

    var glyph: TabGlyph {
        switch self {
        case .home: .product(.home)
        case .search: .product(.navigationSearch)
        case .settings: .product(.navigationSettings)
        case .favourites: .product(.heart)
        case .playlists: .product(.playlist)
        case .albums: .product(.album)
        case .artists: .product(.artist)
        case .downloads: .product(.download)
        case .bookmarks: .product(.bookmark)
        case .library: .system("music.note.list")
        case .podcasts: .system("mic")
        case .live: .system("dot.radiowaves.left.and.right")
        case .songs: .system("music.note")
        }
    }

    /// An SF Symbol for the lists that still draw one.
    var systemImage: String {
        switch glyph {
        case let .system(name): name
        case .product:
            switch self {
            case .home: "house"
            case .search: "magnifyingglass"
            case .settings: "gearshape"
            case .favourites: "heart"
            case .playlists: "music.note.list"
            case .albums: "square.stack"
            case .artists: "music.mic"
            case .downloads: "arrow.down.circle"
            default: "bookmark"
            }
        }
    }

    /// The collection section a destination opens, for those that are one.
    var collectionSection: CollectionSection? {
        switch self {
        case .favourites: .favourites
        case .playlists: .playlists
        case .songs: .allTracks
        case .albums: .albums
        case .artists: .artists
        case .bookmarks: .bookmarks
        case .live: .radio
        default: nil
        }
    }

    @MainActor
    func isAvailable(in session: StationSessionStore) -> Bool {
        switch self {
        case .home, .library, .settings, .favourites, .playlists, .songs, .albums, .artists, .bookmarks: true
        case .live: session.capabilities.contains(.radio)
        case .podcasts: session.podcastDirectoryScope != nil
        case .downloads: session.capabilities.contains(.downloadQueue)
        case .search: session.searchHistoryOwner != nil
        }
    }
}
