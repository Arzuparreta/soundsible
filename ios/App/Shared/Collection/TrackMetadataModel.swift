import Foundation
import SoundsibleContract
import SoundsibleCore
import UIKit

/// The track metadata editor: its fields, what the account may change, and
/// the writes to the station. The sheet only presents it.
@MainActor
@Observable
final class TrackMetadataModel {
    let file: CollectionSong
    let generation: UUID

    var title: String
    var artist: String
    var album: String
    var albumArtist: String
    private(set) var busy = false
    private(set) var failure: String?

    private let app: AppModel

    init(file: CollectionSong, generation: UUID, app: AppModel) {
        self.file = file
        self.generation = generation
        self.app = app
        title = file.title
        artist = file.artist
        album = file.album ?? ""
        albumArtist = file.albumArtist ?? ""
    }

    private var currentFile: CollectionSong? {
        guard app.session.pairingGeneration == generation, let ref = file.fileRef else { return nil }
        return app.collectionStore.collection?.editableMusicFile(ref: ref)
    }

    var artwork: MediaPath? {
        currentFile.flatMap { app.collectionStore.collection?.fileArtwork($0) }
    }

    /// False while a write runs, once the pairing changed, or without rights.
    var canEdit: Bool {
        !busy && currentFile != nil && app.collectionStore.canEditTrackMetadata
    }

    var pairingGeneration: UUID { app.session.pairingGeneration }

    /// Saves the fields; true when the station accepted them.
    func save() async -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = album.trimmingCharacters(in: .whitespacesAndNewlines)
        let albumArtist = albumArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        let client = app.client
        return await write { station, ref in
            try await client.editTrackMetadata(
                title, artist: artist, album: album, albumArtist: albumArtist.isEmpty ? nil : albumArtist,
                ref: ref, using: station
            )
        }
    }

    func removeCover() async {
        let client = app.client
        _ = await write { station, ref in
            try await client.removeTrackArtwork(ref: ref, using: station)
        }
    }

    /// Uploads the picked image, re-encoded as JPEG and capped at 20 MB.
    func uploadCover(_ load: @escaping @MainActor () async throws -> Data?) async {
        let client = app.client
        _ = await write { station, ref in
            guard let original = try await load(),
                  let image = UIImage(data: original)?.jpegData(compressionQuality: 0.9),
                  image.count <= 20 * 1024 * 1024 else {
                throw SoundsibleError.transport(String(localized: "Could not prepare the cover image."))
            }
            try await client.uploadTrackArtwork(image, ref: ref, using: station)
        }
    }

    private func write(
        operation: @escaping @MainActor (ServerConnection, Ref) async throws -> Void
    ) async -> Bool {
        guard !busy, app.collectionStore.canEditTrackMetadata, let ref = currentFile?.fileRef else { return false }
        busy = true
        failure = nil
        defer { busy = false }
        do {
            try await app.collectionStore.writeTrackMetadata(ref: ref, generation: generation) { station in
                try await operation(station, ref)
            }
            return true
        } catch {
            failure = error.localizedDescription
            return false
        }
    }
}
