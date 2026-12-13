import SoundsibleContract
import SoundsibleCore
import SwiftUI

/// Convenience wrapper to trigger `CollectionControls`'s playlist picker for a song ref
/// or batch-add songs to an existing or newly created playlist.
struct AddToPlaylistSheet: View {
    let songRef: Ref
    let controls: CollectionControls

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var creating = false
    @State private var busy = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                if let failure {
                    Text(failure).foregroundStyle(.red).font(.footnote)
                }
                if creating {
                    Section {
                        TextField(collectionText("playlists.newPlaceholder"), text: $newName)
                            .submitLabel(.done)
                            .onSubmit(createAndAdd)
                        Button(collectionText("playlists.newConfirm"), action: createAndAdd)
                            .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
                    }
                } else {
                    if model.canEditPlaylists {
                        Button {
                            creating = true
                        } label: {
                            Label(collectionText("playlists.new"), systemImage: "plus")
                        }
                    }
                    let playlists = model.collection?.playlists ?? []
                    if playlists.isEmpty {
                        Text(collectionText("playlistPicker.empty")).foregroundStyle(.secondary)
                    } else {
                        ForEach(playlists, id: \.ref) { playlist in
                            Button(playlist.name) {
                                add(to: playlist.ref)
                            }
                            .disabled(!model.canManageCollection || busy)
                        }
                    }
                }
            }
            .navigationTitle(collectionText("trackActions.addToPlaylist"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(StationMessages.shell("common.cancel")) {
                        if creating {
                            creating = false
                        } else {
                            dismiss()
                        }
                    }
                    .disabled(busy)
                }
            }
        }
        .interactiveDismissDisabled(busy)
    }

    private func add(to playlist: Ref) {
        guard !busy else { return }
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                try await controls.run(.addToPlaylist, CommandRequest(ref: songRef, playlist: playlist), on: model)
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func createAndAdd() {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !busy else { return }
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                let created = try await controls.run(
                    .createPlaylist,
                    CommandRequest(ref: "station:collection", name: trimmed),
                    on: model
                )
                guard let ref = created.item else {
                    dismiss()
                    return
                }
                try await controls.run(.addToPlaylist, CommandRequest(ref: songRef, playlist: ref), on: model)
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
