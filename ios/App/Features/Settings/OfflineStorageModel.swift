import Foundation
import SoundsibleCore

/// The offline copies of one owner: their budget and the ways to remove them.
@MainActor
@Observable
final class OfflineStorageModel {
    private(set) var artworkCleared = false

    private let owner: String
    private var app: AppModel?

    init(owner: String) {
        self.owner = owner
    }

    func bind(_ app: AppModel) {
        self.app = app
    }

    private var offline: OfflineStore? {
        guard let store = app?.offline, store.owner == owner else { return nil }
        return store
    }

    var budget: Int64 {
        get { offline?.byteBudget ?? 0 }
        set { offline?.byteBudget = newValue == 0 ? nil : newValue }
    }

    func clearArtworkCache() {
        app?.artworkService?.invalidateAll()
        artworkCleared = true
    }

    func removeAll() {
        offline?.removeEverything()
    }

    func retry(_ id: String) {
        guard let connection = app?.session.pairedConnection else { return }
        offline?.retry(id, connection: connection)
    }

    func removeTransfer(_ id: String) {
        offline?.removeTransfer(id, owner: owner)
    }

    func removeTrack(_ track: OfflineTrack) {
        offline?.removeTrack(track, owner: owner)
    }
}
