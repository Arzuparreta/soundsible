import CoreSpotlight
import Foundation
import SoundsibleContract
import SoundsibleCore
import UniformTypeIdentifiers

@MainActor
final class SpotlightIndexer {
    private struct Entry: Sendable {
        let uniqueIdentifier: String
        let title: String
        let subtitle: String?
        let keywords: [String]
        let isAudio: Bool
    }

    private static let domainIdentifier = "com.soundsible.library"
    private static let maxIndexedItems = 500

    private var indexTask: Task<Void, Never>?

    func scheduleIndex(collection: SyncCollection) {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        indexTask?.cancel()
        let entries = buildEntries(from: collection)
        indexTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(500))
                try await Self.commit(entries: entries, domainIdentifier: Self.domainIdentifier)
            } catch is CancellationError {
                return
            } catch {
                Log.lifecycle.debug("Spotlight indexing skipped: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func clearAll() {
        indexTask?.cancel()
        indexTask = nil
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        Task {
            do {
                try await Self.clear(domainIdentifier: Self.domainIdentifier)
            } catch {
                Log.lifecycle.debug("Spotlight cleanup failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func buildEntries(from collection: SyncCollection) -> [Entry] {
        var entries: [Entry] = []
        entries.reserveCapacity(Self.maxIndexedItems)

        for playlist in collection.playlists {
            guard entries.count < Self.maxIndexedItems else { break }
            entries.append(Entry(
                uniqueIdentifier: "spotlight:playlist:\(playlist.ref)",
                title: playlist.name,
                subtitle: StationMessages.main("playlists.title"),
                keywords: [playlist.name],
                isAudio: false
            ))
        }

        for album in collection.items(for: "albums").items {
            guard entries.count < Self.maxIndexedItems else { break }
            entries.append(Entry(
                uniqueIdentifier: "spotlight:album:\(album.id)",
                title: album.title,
                subtitle: album.subtitle.isEmpty ? album.artist : album.subtitle,
                keywords: [album.title, album.artist].filter { !$0.isEmpty },
                isAudio: false
            ))
        }

        for artist in collection.items(for: "artists").items {
            guard entries.count < Self.maxIndexedItems else { break }
            entries.append(Entry(
                uniqueIdentifier: "spotlight:artist:\(artist.id)",
                title: artist.title,
                subtitle: StationMessages.main("library.artists"),
                keywords: [artist.title],
                isAudio: false
            ))
        }

        for song in collection.items(for: "all-tracks").items {
            guard entries.count < Self.maxIndexedItems else { break }
            let id = song.trackID ?? song.id
            entries.append(Entry(
                uniqueIdentifier: "spotlight:track:\(id)",
                title: song.title,
                subtitle: [song.artist, song.album].filter { !$0.isEmpty }.joined(separator: " — "),
                keywords: [song.title, song.artist, song.album].filter { !$0.isEmpty },
                isAudio: true
            ))
        }

        return entries
    }

    private nonisolated static func commit(entries: [Entry], domainIdentifier: String) async throws {
        let items = entries.map { entry -> CSSearchableItem in
            let type: UTType = entry.isAudio ? .audio : .content
            let attributes = CSSearchableItemAttributeSet(contentType: type)
            attributes.title = entry.title
            attributes.contentDescription = entry.subtitle
            attributes.keywords = entry.keywords
            return CSSearchableItem(
                uniqueIdentifier: entry.uniqueIdentifier,
                domainIdentifier: domainIdentifier,
                attributeSet: attributes
            )
        }
        try await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domainIdentifier])
        if !items.isEmpty {
            try await CSSearchableIndex.default().indexSearchableItems(items)
        }
    }

    private nonisolated static func clear(domainIdentifier: String) async throws {
        try await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domainIdentifier])
    }
}
