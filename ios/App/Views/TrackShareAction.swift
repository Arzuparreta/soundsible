import Foundation
import SoundsibleCore
import SwiftUI

struct TrackShareAction: View {
    let url: URL

    var body: some View {
        ShareLink(item: url) {
            Label(collectionText("trackActions.share"), systemImage: "square.and.arrow.up")
        }
    }
}

extension OfflineStore {
    func trackShareURL(for item: CarItem, in collection: SyncCollection?) -> URL? {
        item.trackShareURL(in: collection, heldTrackID: heldTrackID(for: item))
    }
}
