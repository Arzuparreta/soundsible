import AppIntents
import Foundation
import SoundsibleContract
import SoundsibleCore

/// The names Siri can say: the account's playlists, artists, albums and
/// followed shows, projected once per collection change.
///
/// Entity queries read these lists instead of walking the collection, and the
/// App Shortcuts that carry a name in the phrase ("Play <playlist> on
/// Soundsible") are told to relearn their values only when a name changed.
@MainActor
final class SiriVocabulary {
    static let shared = SiriVocabulary()

    struct Entry: Equatable, Sendable {
        let id: String
        let name: String
        let detail: String?
        let size: Int
    }

    /// How many artists and albums Siri is taught by name. Shortcut phrases
    /// are compiled per value, so a library of thousands keeps the ones with
    /// the most songs; any other name is still found when asked for in full.
    static let suggestedGroupLimit = 150

    private(set) var playlists: [Entry] = []
    private(set) var artists: [Entry] = []
    private(set) var albums: [Entry] = []
    private(set) var shows: [Entry] = []
    private var signature: Int?

    private init() {}

    func update(from collection: SyncCollection) {
        playlists = collection.playlists.map { playlist in
            Entry(id: playlist.ref, name: playlist.name, detail: nil, size: playlist.itemIds?.count ?? playlist.items.count)
        }
        artists = collection.artistGroups.map(Self.entry)
        albums = collection.albumGroups.map(Self.entry)
        shows = collection.items(for: "podcasts").items.map { show in
            Entry(id: show.id, name: show.title, detail: show.subtitle.isEmpty ? nil : show.subtitle, size: 0)
        }

        var hasher = Hasher()
        for entry in playlists + suggested(artists) + suggested(albums) + shows {
            hasher.combine(entry.id)
            hasher.combine(entry.name)
        }
        let next = hasher.finalize()
        guard next != signature else { return }
        signature = next
        SoundsibleShortcuts.updateAppShortcutParameters()
    }

    /// Waits for the stored pairing and cached collection of a process Siri
    /// started, so a query never answers from an empty vocabulary.
    func prepared() async -> SiriVocabulary {
        await SiriActions.shared.app?.ensurePrepared()
        return self
    }

    func suggested(_ entries: [Entry]) -> [Entry] {
        guard entries.count > Self.suggestedGroupLimit else { return entries }
        return Array(entries.sorted { $0.size > $1.size }.prefix(Self.suggestedGroupLimit))
    }

    func matching(_ phrase: String, in entries: [Entry]) -> [Entry] {
        let candidates = entries.map { SpokenNameMatch.Candidate(id: $0.id, name: $0.name, detail: $0.detail) }
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return SpokenNameMatch.rank(phrase, in: candidates).compactMap { byID[$0] }
    }

    private static func entry(_ group: SyncLibraryGroup) -> Entry {
        let detail = group.subtitle?.trimmingCharacters(in: .whitespaces)
        return Entry(id: group.ref, name: group.name, detail: detail?.isEmpty == false ? detail : nil, size: group.fileIds.count)
    }
}
