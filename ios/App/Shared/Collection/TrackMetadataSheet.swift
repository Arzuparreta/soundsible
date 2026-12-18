import PhotosUI
import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
import UIKit

struct TrackMetadataSheet: View {
    let file: CollectionSong
    let generation: UUID

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var artist: String
    @State private var album: String
    @State private var albumArtist: String
    @State private var photo: PhotosPickerItem?
    @State private var busy = false
    @State private var failure: String?
    private let design = DesignAppearance()

    init(file: CollectionSong, generation: UUID) {
        self.file = file
        self.generation = generation
        _title = State(initialValue: file.title)
        _artist = State(initialValue: file.artist)
        _album = State(initialValue: file.album ?? "")
        _albumArtist = State(initialValue: file.albumArtist ?? "")
    }

    private var currentFile: CollectionSong? {
        guard model.session.pairingGeneration == generation, let ref = file.fileRef else { return nil }
        return model.collectionStore.collection?.editableMusicFile(ref: ref)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    MediaArtwork(path: currentFile.flatMap { model.collectionStore.collection?.fileArtwork($0) })
                        .frame(width: 84, height: 84)
                        .clipShape(.rect(cornerRadius: DesignTokens.radiusMd))
                        .overlay {
                            RoundedRectangle(cornerRadius: DesignTokens.radiusMd)
                                .stroke(design.palette.hairlineSoft.swiftUIColor, lineWidth: 1)
                        }
                    PhotosPicker(selection: $photo, matching: .images) {
                        Label(StationMessages.main("metadataEditor.uploadCover"), systemImage: "photo")
                    }
                    Button(StationMessages.main("metadataEditor.removeCover"), role: .destructive) {
                        write { station, ref in
                            try await model.client.removeTrackArtwork(ref: ref, using: station)
                        }
                    }
                }
                .disabled(busy || currentFile == nil || !model.collectionStore.canEditTrackMetadata)
                Section {
                    TextField(StationMessages.main("metadataEditor.fieldTitle"), text: $title)
                    TextField(StationMessages.main("metadataEditor.fieldArtist"), text: $artist)
                    TextField(StationMessages.main("metadataEditor.fieldAlbum"), text: $album)
                    TextField(StationMessages.main("metadataEditor.fieldAlbumArtist"), text: $albumArtist)
                }
                .disabled(busy || currentFile == nil || !model.collectionStore.canEditTrackMetadata)
                FormNoticeSection(message: failure)
            }
            .overlay(alignment: .bottom) {
                if busy { BusyPillOverlay() }
            }
            .navigationTitle(StationMessages.main("metadataEditor.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(StationMessages.main("metadataEditor.cancel")) { dismiss() }
                        .disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(StationMessages.main("metadataEditor.save"), action: save)
                        .disabled(busy || currentFile == nil || !model.collectionStore.canEditTrackMetadata)
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .onChange(of: model.session.pairingGeneration) { _, value in
            if value != generation { dismiss() }
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            write { station, ref in
                guard let original = try await item.loadTransferable(type: Data.self),
                      let image = UIImage(data: original)?.jpegData(compressionQuality: 0.9),
                      image.count <= 20 * 1024 * 1024 else {
                    throw SoundsibleError.transport(String(localized: "Could not prepare the cover image."))
                }
                try await model.client.uploadTrackArtwork(image, ref: ref, using: station)
            }
        }
    }

    private func save() {
        let title = self.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = self.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = self.album.trimmingCharacters(in: .whitespacesAndNewlines)
        let albumArtist = self.albumArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        write(close: true) { station, ref in
            try await model.client.editTrackMetadata(
                title, artist: artist, album: album, albumArtist: albumArtist.isEmpty ? nil : albumArtist,
                ref: ref, using: station
            )
        }
    }

    private func write(
        close: Bool = false,
        operation: @escaping @MainActor (ServerConnection, Ref) async throws -> Void
    ) {
        guard !busy, model.collectionStore.canEditTrackMetadata, let ref = currentFile?.fileRef else { return }
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                try await model.collectionStore.writeTrackMetadata(ref: ref, generation: generation) { station in
                    try await operation(station, ref)
                }
                if close { dismiss() }
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
