import SoundsibleContract
import SoundsibleCore
import SwiftUI

/// The same request verbs apply to a station Page and a local Sync row.
struct PlaybackRequestActions: View {
    let item: PlayableItem
    let actions: [Action]
    @Environment(PlayerModel.self) private var player

    var body: some View {
        if actions.contains(.playNext) {
            Button {
                player.request(item, playNext: true)
            } label: {
                Label(StationMessages.main("trackActions.playNext"),
                      systemImage: "text.line.first.and.arrowtriangle.forward")
            }
        }
        if actions.contains(.addToQueue) {
            Button {
                player.request(item, playNext: false)
            } label: {
                Label(StationMessages.main("trackActions.addToQueue"),
                      systemImage: "text.append")
            }
        }
    }
}
