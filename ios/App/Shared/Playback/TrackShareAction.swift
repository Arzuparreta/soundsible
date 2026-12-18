import SoundsibleCore
import SwiftUI

struct TrackShareAction: View {
    let item: PlayableItem

    @Environment(AppModel.self) private var model
    @Environment(OfflineStore.self) private var offline

    var body: some View {
        let text = TrackSharePolicy.text(title: item.title, artist: item.artist)
        if let url = item.trackShareURL(in: model.collectionStore.collection, heldTrackID: offline.heldTrackID(for: item)) {
            ShareLink(item: url, subject: Text(item.title), message: Text(text)) {
                shareLabel
            }
        } else {
            ShareLink(item: text, subject: Text(item.title)) {
                shareLabel
            }
        }
    }

    private var shareLabel: some View {
        Label(StationMessages.main("trackActions.share"), systemImage: "square.and.arrow.up")
    }
}
