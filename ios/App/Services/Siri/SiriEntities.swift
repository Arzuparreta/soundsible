import AppIntents
import Foundation

// The account's playlists, artists, albums and followed shows as App Intents
// entities, so Siri can carry their names in a phrase and Shortcuts can offer
// them as choices. Every query waits for the cached collection first: Siri
// may ask before the app has ever shown a window in this process.

nonisolated struct PlaylistEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("native.siri.entity.playlist", table: "Station")
    )
    static let defaultQuery = PlaylistQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

nonisolated struct PlaylistQuery: EntityStringQuery {
    func entities(for identifiers: [PlaylistEntity.ID]) async throws -> [PlaylistEntity] {
        await SiriEntityLookup.playlists(ids: identifiers)
    }

    func entities(matching string: String) async throws -> [PlaylistEntity] {
        await SiriEntityLookup.playlists(matching: string)
    }

    func suggestedEntities() async throws -> [PlaylistEntity] {
        await SiriEntityLookup.playlists(ids: nil)
    }
}

nonisolated struct ArtistEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("native.siri.entity.artist", table: "Station")
    )
    static let defaultQuery = ArtistQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

nonisolated struct ArtistQuery: EntityStringQuery {
    func entities(for identifiers: [ArtistEntity.ID]) async throws -> [ArtistEntity] {
        await SiriEntityLookup.groups(.artists, ids: identifiers).map { ArtistEntity(id: $0.id, name: $0.name) }
    }

    func entities(matching string: String) async throws -> [ArtistEntity] {
        await SiriEntityLookup.groups(.artists, matching: string).map { ArtistEntity(id: $0.id, name: $0.name) }
    }

    func suggestedEntities() async throws -> [ArtistEntity] {
        await SiriEntityLookup.groups(.artists, ids: nil).map { ArtistEntity(id: $0.id, name: $0.name) }
    }
}

nonisolated struct AlbumEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("native.siri.entity.album", table: "Station")
    )
    static let defaultQuery = AlbumQuery()

    let id: String
    let name: String
    let artist: String?

    var displayRepresentation: DisplayRepresentation {
        if let artist {
            return DisplayRepresentation(title: "\(name)", subtitle: "\(artist)")
        }
        return DisplayRepresentation(title: "\(name)")
    }
}

nonisolated struct AlbumQuery: EntityStringQuery {
    func entities(for identifiers: [AlbumEntity.ID]) async throws -> [AlbumEntity] {
        await SiriEntityLookup.groups(.albums, ids: identifiers).map(Self.entity)
    }

    func entities(matching string: String) async throws -> [AlbumEntity] {
        await SiriEntityLookup.groups(.albums, matching: string).map(Self.entity)
    }

    func suggestedEntities() async throws -> [AlbumEntity] {
        await SiriEntityLookup.groups(.albums, ids: nil).map(Self.entity)
    }

    private static func entity(_ entry: SiriEntityLookup.Named) -> AlbumEntity {
        AlbumEntity(id: entry.id, name: entry.name, artist: entry.detail)
    }
}

nonisolated struct PodcastShowEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("native.siri.entity.show", table: "Station")
    )
    static let defaultQuery = PodcastShowQuery()

    let id: String
    let name: String
    let author: String?

    var displayRepresentation: DisplayRepresentation {
        if let author {
            return DisplayRepresentation(title: "\(name)", subtitle: "\(author)")
        }
        return DisplayRepresentation(title: "\(name)")
    }
}

nonisolated struct PodcastShowQuery: EntityStringQuery {
    func entities(for identifiers: [PodcastShowEntity.ID]) async throws -> [PodcastShowEntity] {
        await SiriEntityLookup.groups(.shows, ids: identifiers).map(Self.entity)
    }

    func entities(matching string: String) async throws -> [PodcastShowEntity] {
        await SiriEntityLookup.groups(.shows, matching: string).map(Self.entity)
    }

    func suggestedEntities() async throws -> [PodcastShowEntity] {
        await SiriEntityLookup.groups(.shows, ids: nil).map(Self.entity)
    }

    private static func entity(_ entry: SiriEntityLookup.Named) -> PodcastShowEntity {
        PodcastShowEntity(id: entry.id, name: entry.name, author: entry.detail)
    }
}

/// The library shelves a phrase can name without a list of values to learn.
nonisolated enum LibraryShelf: String, AppEnum {
    case favourites
    case library
    case downloads

    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("native.siri.shelf.type", table: "Station")
    )
    static let caseDisplayRepresentations: [LibraryShelf: DisplayRepresentation] = [
        .favourites: DisplayRepresentation(
            title: LocalizedStringResource("native.siri.shelf.favourites", table: "Station"),
            synonyms: [LocalizedStringResource("native.siri.shelf.favouritesAlt", table: "Station")]
        ),
        .library: DisplayRepresentation(
            title: LocalizedStringResource("native.siri.shelf.library", table: "Station"),
            synonyms: [LocalizedStringResource("native.siri.shelf.libraryAlt", table: "Station")]
        ),
        .downloads: DisplayRepresentation(
            title: LocalizedStringResource("native.siri.shelf.downloads", table: "Station"),
            synonyms: [LocalizedStringResource("native.siri.shelf.downloadsAlt", table: "Station")]
        ),
    ]
}

/// Main-actor reads of `SiriVocabulary` for the nonisolated queries above.
@MainActor
enum SiriEntityLookup {
    enum Group: Sendable {
        case artists
        case albums
        case shows
    }

    struct Named: Sendable {
        let id: String
        let name: String
        let detail: String?
    }

    static func playlists(ids: [String]?) async -> [PlaylistEntity] {
        let vocabulary = await SiriVocabulary.shared.prepared()
        return select(vocabulary.playlists, ids: ids, suggested: vocabulary.playlists)
            .map { PlaylistEntity(id: $0.id, name: $0.name) }
    }

    static func playlists(matching phrase: String) async -> [PlaylistEntity] {
        let vocabulary = await SiriVocabulary.shared.prepared()
        return vocabulary.matching(phrase, in: vocabulary.playlists).map { PlaylistEntity(id: $0.id, name: $0.name) }
    }

    static func groups(_ group: Group, ids: [String]?) async -> [Named] {
        let vocabulary = await SiriVocabulary.shared.prepared()
        let entries = entries(group, in: vocabulary)
        return select(entries, ids: ids, suggested: vocabulary.suggested(entries)).map(named)
    }

    static func groups(_ group: Group, matching phrase: String) async -> [Named] {
        let vocabulary = await SiriVocabulary.shared.prepared()
        return vocabulary.matching(phrase, in: entries(group, in: vocabulary)).map(named)
    }

    private static func entries(_ group: Group, in vocabulary: SiriVocabulary) -> [SiriVocabulary.Entry] {
        switch group {
        case .artists: vocabulary.artists
        case .albums: vocabulary.albums
        case .shows: vocabulary.shows
        }
    }

    private static func select(
        _ entries: [SiriVocabulary.Entry], ids: [String]?, suggested: [SiriVocabulary.Entry]
    ) -> [SiriVocabulary.Entry] {
        guard let ids else { return suggested }
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }

    private static func named(_ entry: SiriVocabulary.Entry) -> Named {
        Named(id: entry.id, name: entry.name, detail: entry.detail)
    }
}
