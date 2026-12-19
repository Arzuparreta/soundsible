import SoundsibleContract
import SoundsibleCore

/// What a collection screen lists, derived once per (collection, sort, filter,
/// search text) rather than in `body`.
struct LibraryProjection {
    struct Key: Equatable {
        let version: Int
        let section: String?
        let localeID: String
        let albumSort: AlbumBrowsePolicy.Sort
        let albumFilter: AlbumBrowsePolicy.Filter
        let songsSort: LibrarySongsPolicy.Sort
        let songsFilter: String
    }

    let rows: [BrowseCollectionFilter.Row]
    /// The items in row order; a row's `playbackIndex` indexes into it.
    let playbackList: [PlayableItem]
    let playable: [PlayableItem]
    let hasOfflineCopies: Bool
}
