import Foundation
import SoundsibleContract
import SoundsibleCore
import SwiftUI

/// Presentation state owned by the screen, so a context menu can dismiss
/// without dismissing the picker or losing command feedback.
@Observable
final class CollectionControls {
    nonisolated struct PlaylistPickRequest: Sendable {
        let id = UUID()
        let songs: [Ref]
        let onAdded: (@MainActor @Sendable () -> Void)?

        init(songs: [Ref], onAdded: (@MainActor @Sendable () -> Void)? = nil) {
            self.songs = songs
            self.onAdded = onAdded
        }
    }

    nonisolated enum Sheet: Identifiable {
        case pickPlaylist(PlaylistPickRequest)
        case createPlaylist
        case renamePlaylist(SyncPlaylist, expectedIDs: [String])
        case playlistArtwork(Ref)
        case trackMetadata(CollectionSong, generation: UUID)

        var id: String {
            switch self {
            case let .pickPlaylist(request): "pick:\(request.id)"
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
    func run(_ verb: CommandVerb, _ request: CommandRequest, on store: CollectionStore) async throws -> CommandResult {
        guard store.canManageCollection else { throw CollectionActionError.unavailable }
        switch verb {
        case .createPlaylist, .updatePlaylist, .deletePlaylist:
            guard store.canEditPlaylists else { throw CollectionActionError.unavailable }
        case .duplicatePlaylist:
            guard store.canDuplicatePlaylists else { throw CollectionActionError.unavailable }
        case .reorderPlaylists:
            guard store.canReorderPlaylists else { throw CollectionActionError.unavailable }
        default:
            break
        }
        let result = try await store.perform(verb, request)
        switch result.status {
        case .done, .unchanged: return result
        case .needsReview: throw CollectionActionError.needsReview
        default: throw CollectionActionError.incomplete
        }
    }

    func perform(
        _ verb: CommandVerb, _ request: CommandRequest, on store: CollectionStore,
        presentsAlert: Bool = true,
        onFailure: @MainActor (Error) -> Void = { _ in },
        completion: @MainActor () -> Void = {}
    ) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await run(verb, request, on: store)
            completion()
        } catch {
            if presentsAlert {
                self.error = error.localizedDescription
            }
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
        if model.collectionStore.canDuplicatePlaylists {
            Button {
                let request = CommandRequest(
                    ref: ref,
                    copySuffix: StationMessages.shell("toast.playlistDuplicateSuffix"),
                    numberedCopySuffix: StationMessages.text(Message(
                        catalogue: "shell", key: "toast.playlistDuplicateSuffixN", params: ["n": "{n}"]
                    ))
                )
                Task { await controls.perform(.duplicatePlaylist, request, on: model.collectionStore) }
            } label: {
                Label(StationMessages.main("playlistActions.duplicate"), systemImage: "plus.square.on.square")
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
        let available = model.collectionStore.collectionActions(for: ref, declared: actions, keys: keys)
        if model.collectionStore.canEditTrackMetadata,
           let file = model.collectionStore.collection?.editableMusicFile(ref: metadataRef ?? ref, trackID: trackID) {
            Button {
                controls.sheet = .trackMetadata(file, generation: model.session.pairingGeneration)
            } label: {
                Label(StationMessages.main("trackActions.editData"), systemImage: "pencil")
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
                        title: StationMessages.main("collection.unsave"),
                        message: String(localized: "Remove “\(title)” from your library?"),
                        button: StationMessages.main("trackActions.deleteConfirm")
                    ) {
                        Task { await controls.perform(.unsave, CommandRequest(ref: ref), on: model.collectionStore) }
                    }
                } label: {
                    Label(StationMessages.main("collection.unsave"), systemImage: "minus.circle")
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
                controls.sheet = .pickPlaylist(.init(songs: [ref]))
            } label: {
                Label(StationMessages.main("trackActions.addToPlaylist"), systemImage: "text.badge.plus")
            }
            .disabled(controls.busy)
        }
    }

    private func button(_ key: String, symbol: String, verb: CommandVerb) -> some View {
        Button {
            Task { await controls.perform(verb, CommandRequest(ref: ref), on: model.collectionStore) }
        } label: {
            Label(StationMessages.main(key), systemImage: symbol)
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
                    BusyPillOverlay(accessibilityLabel: String(localized: "Updating collection"))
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
                isPresented: .isPresent($controls.confirmation),
                titleVisibility: .visible,
                presenting: controls.confirmation
            ) { confirmation in
                Button(confirmation.button, role: .destructive) { confirmation.action() }
            } message: { confirmation in
                Text(confirmation.message)
            }
            .errorAlert(message: $controls.error)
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

    private var pickRequest: CollectionControls.PlaylistPickRequest? {
        if case let .pickPlaylist(request) = destination { return request }
        return nil
    }

    private var songs: [Ref] { pickRequest?.songs ?? [] }

    private var renaming: SyncPlaylist? {
        if case let .renamePlaylist(list, _) = destination { return list }
        return nil
    }

    private var showingName: Bool {
        songs.isEmpty || creatingFromPicker
    }

    private var title: String {
        if !showingName {
            if songs.count > 1 {
                return StationMessages.native("selection.addToPlaylistCount", params: ["count": "\(songs.count)"])
            }
            return StationMessages.main("trackActions.addToPlaylist")
        }
        return StationMessages.main(renaming == nil ? "playlists.new" : "playlistActions.renameTitle")
    }

    private var nameInput: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Group {
                if showingName {
                    Form {
                        TextField(StationMessages.main("playlists.newPlaceholder"), text: $name)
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
                        Button(StationMessages.main(renaming == nil ? "playlists.newConfirm" : "playlistActions.renameConfirm")) {
                            submitName()
                        }
                        .disabled(!canSubmitName)
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if busy { BusyPillOverlay() }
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
            if model.collectionStore.canEditPlaylists {
                Button {
                    failure = nil
                    name = ""
                    creatingFromPicker = true
                } label: {
                    Label(StationMessages.main("playlists.new"), systemImage: "plus")
                }
            }
            let playlists = model.collectionStore.collection?.playlists ?? []
            ForEach(playlists, id: \.ref) { playlist in
                Button(playlist.name) { add(to: playlist.ref) }
                    .disabled(!model.collectionStore.canManageCollection)
            }
            if let createdPlaylist, !playlists.contains(where: { $0.ref == createdPlaylist.ref }) {
                Button(createdPlaylist.name) { add(to: createdPlaylist.ref) }
                    .disabled(!model.collectionStore.canManageCollection)
            } else if playlists.isEmpty {
                Text(StationMessages.main("playlistPicker.empty")).foregroundStyle(.secondary)
            }
        }
    }

    private func errorLabel(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.circle")
            .foregroundStyle(.secondary)
    }

    private var canSubmitName: Bool {
        !busy && model.collectionStore.canEditPlaylists && !nameInput.isEmpty && nameInput != renaming?.name
    }

    private func submitName() {
        let submittedName = nameInput
        run {
            if case let .renamePlaylist(playlist, expectedIDs) = destination {
                try await controls.run(
                    .updatePlaylist, CommandRequest(ref: playlist.ref, name: submittedName, expectedTrackIds: expectedIDs),
                    on: model.collectionStore
                )
            } else {
                let result = try await controls.run(
                    .createPlaylist, CommandRequest(ref: "station:collection", name: submittedName), on: model.collectionStore
                )
                if !songs.isEmpty {
                    guard let ref = result.item else { throw CollectionActionError.incomplete }
                    createdPlaylist = (ref, submittedName)
                    creatingFromPicker = false
                    try await commitSongs(to: ref)
                    pickRequest?.onAdded?()
                }
            }
        }
    }

    private func add(to playlist: Ref) {
        guard !songs.isEmpty else { return }
        run {
            try await commitSongs(to: playlist)
            pickRequest?.onAdded?()
        }
    }

    private func commitSongs(to playlist: Ref) async throws {
        if songs.count == 1, let single = songs.first {
            try await controls.run(.addToPlaylist, CommandRequest(ref: single, playlist: playlist), on: model.collectionStore)
        } else {
            _ = try await model.collectionStore.addTracks(songs, to: playlist)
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
