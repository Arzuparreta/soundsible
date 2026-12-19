import PhotosUI
import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
import UIKit

struct TrackMetadataSheet: View {
    let file: CollectionSong
    let generation: UUID

    @Environment(AppModel.self) private var app

    var body: some View {
        ScreenHost(make: { TrackMetadataModel(file: file, generation: generation, app: app) }) {
            TrackMetadataForm(model: $0)
        }
    }
}

private struct TrackMetadataForm: View {
    @State private var model: TrackMetadataModel
    @Environment(\.dismiss) private var dismiss
    @State private var photo: PhotosPickerItem?
    private let design = DesignAppearance()

    init(model: TrackMetadataModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    MediaArtwork(path: model.artwork)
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
                        Task { await model.removeCover() }
                    }
                }
                .disabled(!model.canEdit)
                Section {
                    TextField(StationMessages.main("metadataEditor.fieldTitle"), text: $model.title)
                    TextField(StationMessages.main("metadataEditor.fieldArtist"), text: $model.artist)
                    TextField(StationMessages.main("metadataEditor.fieldAlbum"), text: $model.album)
                    TextField(StationMessages.main("metadataEditor.fieldAlbumArtist"), text: $model.albumArtist)
                }
                .disabled(!model.canEdit)
                FormNoticeSection(message: model.failure)
            }
            .overlay(alignment: .bottom) {
                if model.busy { BusyPillOverlay() }
            }
            .navigationTitle(StationMessages.main("metadataEditor.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(StationMessages.main("metadataEditor.cancel")) { dismiss() }
                        .disabled(model.busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(StationMessages.main("metadataEditor.save")) {
                        Task { if await model.save() { dismiss() } }
                    }
                    .disabled(!model.canEdit)
                }
            }
        }
        .interactiveDismissDisabled(model.busy)
        .onChange(of: model.pairingGeneration) { _, value in
            if value != model.generation { dismiss() }
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            Task { await model.uploadCover { try await item.loadTransferable(type: Data.self) } }
        }
    }
}
