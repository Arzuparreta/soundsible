import SoundsibleContract
import SoundsibleCore
import SwiftUI

/// Offline copy controls for a single song inside overflow and context menus.
struct TrackOfflineMenuAction: View {
    let item: PlayableItem
    var stationFileID: String? = nil
    var onError: ((String) -> Void)? = nil

    @Environment(AppModel.self) private var app
    @Environment(OfflineStore.self) private var offline

    var body: some View {
        if let station = app.session.pairedConnection, item.isPlayable {
            let synced = app.collectionStore.collection
            let stationSong = synced?.stationSong(for: item)
            let targetItem = stationSong.flatMap { synced?.playable($0) } ?? item
            let resolvedFileID = stationFileID
                ?? CurrentTrackDisplay.editableStationFile(for: targetItem, in: synced)?.id
                ?? stationSong?.id
            if OfflineStore.canPinSingleTrack(targetItem, stationFileID: resolvedFileID) {
                switch offline.trackStatus(for: targetItem, stationFileID: resolvedFileID) {
                case .notDownloaded:
                    Button {
                        app.haptics.impact(.light)
                        Task {
                            do {
                                try await app.pinTrackForOffline(item, stationFileID: stationFileID)
                            } catch {
                                onError?(error.localizedDescription)
                            }
                        }
                    } label: {
                        Label(StationMessages.native("offline.saveCollection"), systemImage: "arrow.down.circle")
                    }
                case .downloading:
                    if offline.canUnpinSingleTrack(targetItem, stationFileID: resolvedFileID) {
                        Button(role: .destructive) {
                            offline.unpinTrack(targetItem, stationFileID: resolvedFileID)
                        } label: {
                            Label(StationMessages.native("offline.cancel"), systemImage: "xmark.circle")
                        }
                    }
                case let .failed(transferID):
                    Button {
                        app.haptics.impact(.light)
                        offline.retry(transferID, connection: station)
                    } label: {
                        Label(StationMessages.shell("common.retry"), systemImage: "arrow.clockwise")
                    }
                    if offline.canUnpinSingleTrack(targetItem, stationFileID: resolvedFileID) {
                        Button(role: .destructive) {
                            offline.unpinTrack(targetItem, stationFileID: resolvedFileID)
                        } label: {
                            Label(StationMessages.native("offline.remove"), systemImage: "trash")
                        }
                    }
                case .downloaded:
                    if offline.canUnpinSingleTrack(targetItem, stationFileID: resolvedFileID) {
                        Button(role: .destructive) {
                            offline.unpinTrack(targetItem, stationFileID: resolvedFileID)
                        } label: {
                            Label(StationMessages.native("offline.remove"), systemImage: "trash")
                        }
                    }
                }
            }
        }
    }
}
