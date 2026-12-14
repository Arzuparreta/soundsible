import Foundation
import SoundsibleContract
import SoundsibleCore
import SwiftUI

nonisolated func collectionText(_ key: String, _ params: [String: String] = [:]) -> String {
    StationMessages.text(Message(catalogue: "main", key: key, params: params))
}

extension AppModel {
    var canManageCollection: Bool {
        canWriteLibrary && stationFailure == nil && collectionFailure == nil
    }

    var canEditPlaylists: Bool {
        canManageCollection && capabilities.contains(.playlistEditing)
    }

    var canDuplicatePlaylists: Bool {
        canManageCollection && capabilities.contains(.playlistDuplication)
    }

    var canReorderPlaylists: Bool {
        canManageCollection && capabilities.contains(.playlistReordering)
    }

    func collectionActions(
        for ref: Ref, declared: [Action], keys: [String] = [], favouriteCanSave: Bool = false
    ) -> [Action] {
        guard let collection else { return [] }
        let actions = collection.collectionActions(
            for: ref, declared: declared, canWrite: canManageCollection, keys: keys, favouriteCanSave: favouriteCanSave
        )
        return actions.filter { action in
            action != .addToPlaylist || canEditPlaylists || !collection.playlists.isEmpty
        }
    }
}

/// Presentation state owned by the screen, so a context menu can dismiss
/// without dismissing the picker or losing command feedback.
@Observable
final class CollectionControls {
    nonisolated enum Sheet: Identifiable {
        case pickPlaylist(song: Ref)
        case createPlaylist
        case renamePlaylist(SyncPlaylist, expectedIDs: [String])
        case playlistArtwork(Ref)
        case trackMetadata(CollectionSong, generation: UUID)

        var id: String {
            switch self {
            case let .pickPlaylist(song): "pick:\(song)"
            case .createPlaylist: "create"
            case let .renamePlaylist(list, _): "rename:\(list.ref)"
            case let .playlistArtwork(ref): "artwork:\(ref)"
            case let .trackMetadata(file, generation): "metadata:\(file.id):\(generation)"
            }
        }
    }

    struct Confirmation {
        let title: String
        let message: String
        let button: String
        let action: @MainActor () -> Void
    }

    var sheet: Sheet?
    var confirmation: Confirmation?
    var error: String?
    var busy = false

    @discardableResult
    func run(_ verb: CommandVerb, _ request: CommandRequest, on model: AppModel) async throws -> CommandResult {
        guard model.canManageCollection else { throw CollectionActionError.unavailable }
        switch verb {
        case .createPlaylist, .updatePlaylist, .deletePlaylist:
            guard model.canEditPlaylists else { throw CollectionActionError.unavailable }
        case .duplicatePlaylist:
            guard model.canDuplicatePlaylists else { throw CollectionActionError.unavailable }
        case .reorderPlaylists:
            guard model.canReorderPlaylists else { throw CollectionActionError.unavailable }
        default:
            break
        }
        let result = try await model.performCollectionCommand(verb, request)
        switch result.status {
        case .done, .unchanged: return result
        case .needsReview: throw CollectionActionError.needsReview
        default: throw CollectionActionError.incomplete
        }
    }

    func perform(
        _ verb: CommandVerb, _ request: CommandRequest, on model: AppModel,
        onFailure: @MainActor (Error) -> Void = { _ in },
        completion: @MainActor () -> Void = {}
    ) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await run(verb, request, on: model)
            completion()
        } catch {
            self.error = error.localizedDescription
            onFailure(error)
        }
    }
}

private nonisolated enum CollectionActionError: LocalizedError {
    case unavailable, needsReview, incomplete

    var errorDescription: String? {
        switch self {
        case .unavailable: String(localized: "Collection changes are unavailable.")
        case .needsReview: String(localized: "The station needs you to choose a recording.")
        case .incomplete: String(localized: "The station did not confirm the change.")
        }
    }
}

struct DuplicatePlaylistButton: View {
    @Environment(AppModel.self) private var model
    let ref: Ref
    let controls: CollectionControls

    var body: some View {
        if model.canDuplicatePlaylists {
            Button {
                let request = CommandRequest(
                    ref: ref,
                    copySuffix: StationMessages.shell("toast.playlistDuplicateSuffix"),
                    numberedCopySuffix: StationMessages.text(Message(
                        catalogue: "shell", key: "toast.playlistDuplicateSuffixN", params: ["n": "{n}"]
                    ))
                )
                Task { await controls.perform(.duplicatePlaylist, request, on: model) }
            } label: {
                Label(collectionText("playlistActions.duplicate"), systemImage: "plus.square.on.square")
            }
            .disabled(controls.busy)
        }
    }
}

struct CollectionActionButtons: View {
    let ref: Ref
    let title: String
    let actions: [Action]
    let controls: CollectionControls
    var keys: [String] = []
    var includesFavourite = true
    var metadataRef: Ref? = nil
    var trackID: String? = nil

    @Environment(AppModel.self) private var model

    private var isBookmark: Bool {
        SyncCollection.bookmarkKind(ref) != nil
    }

    var body: some View {
        let available = model.collectionActions(for: ref, declared: actions, keys: keys)
        if model.canEditTrackMetadata,
           let file = model.collection?.editableMusicFile(ref: metadataRef ?? ref, trackID: trackID) {
            Button {
                controls.sheet = .trackMetadata(file, generation: model.pairingGeneration)
            } label: {
                Label(collectionText("trackActions.editData"), systemImage: "pencil")
            }
            .disabled(controls.busy)
        }
        if available.contains(.save) {
            button(isBookmark ? "savedEntities.save" : "collection.save",
                   symbol: isBookmark ? "bookmark" : "plus.circle", verb: .save)
        }
        if available.contains(.unsave) {
            if isBookmark {
                button("savedEntities.remove", symbol: "bookmark.fill", verb: .unsave)
            } else {
                Button(role: .destructive) {
                    controls.confirmation = CollectionControls.Confirmation(
                        title: collectionText("collection.unsave"),
                        message: String(localized: "Remove “\(title)” from your library?"),
                        button: collectionText("trackActions.deleteConfirm")
                    ) {
                        Task { await controls.perform(.unsave, CommandRequest(ref: ref), on: model) }
                    }
                } label: {
                    Label(collectionText("collection.unsave"), systemImage: "minus.circle")
                }
                .disabled(controls.busy)
            }
        }
        if includesFavourite && available.contains(.favourite) {
            button("trackActions.addFav", symbol: "heart", verb: .favourite)
        }
        if includesFavourite && available.contains(.unfavourite) {
            button("trackActions.removeFav", symbol: "heart.fill", verb: .unfavourite)
        }
        if available.contains(.addToPlaylist) {
            Button {
                controls.sheet = .pickPlaylist(song: ref)
            } label: {
                Label(collectionText("trackActions.addToPlaylist"), systemImage: "text.badge.plus")
            }
            .disabled(controls.busy)
        }
    }

    private func button(_ key: String, symbol: String, verb: CommandVerb) -> some View {
        Button {
            Task { await controls.perform(verb, CommandRequest(ref: ref), on: model) }
        } label: {
            Label(collectionText(key), systemImage: symbol)
        }
        .disabled(controls.busy)
    }
}

extension View {
    func collectionPresentation(_ controls: CollectionControls) -> some View {
        modifier(CollectionPresentation(controls: controls))
    }
}

private struct CollectionPresentation: ViewModifier {
    @Bindable var controls: CollectionControls

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if controls.busy {
                    ProgressView()
                        .accessibilityLabel("Updating collection")
                        .padding()
                        .background(.regularMaterial, in: .capsule)
                        .padding()
                        .allowsHitTesting(false)
                }
            }
            .sheet(item: $controls.sheet) { destination in
                if case let .playlistArtwork(ref) = destination {
                    PlaylistArtworkSheet(ref: ref, controls: controls)
                } else if case let .trackMetadata(file, generation) = destination {
                    TrackMetadataSheet(file: file, generation: generation)
                } else {
                    PlaylistCommandSheet(destination: destination, controls: controls)
                }
            }
            .confirmationDialog(
                controls.confirmation?.title ?? "",
                isPresented: Binding(
                    get: { controls.confirmation != nil },
                    set: { if !$0 { controls.confirmation = nil } }
                ),
                titleVisibility: .visible,
                presenting: controls.confirmation
            ) { confirmation in
                Button(confirmation.button, role: .destructive) { confirmation.action() }
            } message: { confirmation in
                Text(confirmation.message)
            }
            .alert("Could not complete the action", isPresented: Binding(
                get: { controls.error != nil },
                set: { if !$0 { controls.error = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(controls.error ?? "")
            }
    }
}

private struct PlaylistCommandSheet: View {
    let destination: CollectionControls.Sheet
    let controls: CollectionControls

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var creatingFromPicker = false
    @State private var createdPlaylist: (ref: Ref, name: String)?
    @State private var busy = false
    @State private var failure: String?
    @FocusState private var nameFocused: Bool

    private var song: Ref? {
        if case let .pickPlaylist(song) = destination { return song }
        return nil
    }

    private var renaming: SyncPlaylist? {
        if case let .renamePlaylist(list, _) = destination { return list }
        return nil
    }

    private var showingName: Bool {
        song == nil || creatingFromPicker
    }

    private var title: String {
        if !showingName { return collectionText("trackActions.addToPlaylist") }
        return collectionText(renaming == nil ? "playlists.new" : "playlistActions.renameTitle")
    }

    private var nameInput: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Group {
                if showingName {
                    Form {
                        TextField(collectionText("playlists.newPlaceholder"), text: $name)
                            .focused($nameFocused)
                            .submitLabel(.done)
                            .onSubmit { if canSubmitName { submitName() } }
                        if let failure { errorLabel(failure) }
                    }
                } else {
                    picker
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(StationMessages.shell("common.cancel")) {
                        if creatingFromPicker {
                            creatingFromPicker = false
                            failure = nil
                        } else {
                            dismiss()
                        }
                    }
                    .disabled(busy)
                }
                if showingName {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(collectionText(renaming == nil ? "playlists.newConfirm" : "playlistActions.renameConfirm")) {
                            submitName()
                        }
                        .disabled(!canSubmitName)
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if busy { ProgressView().padding().background(.regularMaterial, in: .capsule) }
            }
            .disabled(busy)
        }
        .interactiveDismissDisabled(busy)
        .onAppear { name = renaming?.name ?? "" }
        .task(id: showingName) { nameFocused = showingName }
    }

    private var picker: some View {
        List {
            if let failure { errorLabel(failure) }
            if model.canEditPlaylists {
                Button {
                    failure = nil
                    name = ""
                    creatingFromPicker = true
                } label: {
                    Label(collectionText("playlists.new"), systemImage: "plus")
                }
            }
            let playlists = model.collection?.playlists ?? []
            ForEach(playlists, id: \.ref) { playlist in
                Button(playlist.name) { add(to: playlist.ref) }
                    .disabled(!model.canManageCollection)
            }
            if let createdPlaylist, !playlists.contains(where: { $0.ref == createdPlaylist.ref }) {
                Button(createdPlaylist.name) { add(to: createdPlaylist.ref) }
                    .disabled(!model.canManageCollection)
            } else if playlists.isEmpty {
                Text(collectionText("playlistPicker.empty")).foregroundStyle(.secondary)
            }
        }
    }

    private func errorLabel(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.circle")
            .foregroundStyle(.secondary)
    }

    private var canSubmitName: Bool {
        !busy && model.canEditPlaylists && !nameInput.isEmpty && nameInput != renaming?.name
    }

    private func submitName() {
        let submittedName = nameInput
        run {
            if case let .renamePlaylist(playlist, expectedIDs) = destination {
                try await controls.run(
                    .updatePlaylist, CommandRequest(ref: playlist.ref, name: submittedName, expectedTrackIds: expectedIDs),
                    on: model
                )
            } else {
                let result = try await controls.run(
                    .createPlaylist, CommandRequest(ref: "station:collection", name: submittedName), on: model
                )
                if let song {
                    guard let ref = result.item else { throw CollectionActionError.incomplete }
                    createdPlaylist = (ref, submittedName)
                    creatingFromPicker = false
                    try await controls.run(.addToPlaylist, CommandRequest(ref: song, playlist: ref), on: model)
                }
            }
        }
    }

    private func add(to playlist: Ref) {
        guard let song else { return }
        run {
            try await controls.run(.addToPlaylist, CommandRequest(ref: song, playlist: playlist), on: model)
        }
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                try await operation()
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
