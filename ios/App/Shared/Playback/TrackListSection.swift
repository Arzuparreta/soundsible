import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct TrackListSection: View {
    let title: String
    let items: [PlayableItem]
    var collectionTitle: String? = nil
    var listeningSource: String? = nil
    var limit: Int? = nil
    @Bindable var interactions: PageInteractionController
    var onBeforePlay: ((PlayableItem) -> Void)? = nil

    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var player
    @Environment(OfflineStore.self) private var offline

    var body: some View {
        let visible = limit.map { Array(items.prefix($0)) } ?? items
        if !visible.isEmpty {
            SectionView(title: title) {
                LazyVStack(spacing: 8) {
                    ForEach(Array(visible.enumerated()), id: \.offset) { idx, item in
                        SongRowView(
                            item: item,
                            isPlaying: player.isCurrent(item),
                            isDownloaded: offline.isAvailableOffline(item),
                            onTap: {
                                model.haptics.selection()
                                onBeforePlay?(item)
                                Task {
                                    do {
                                        try await player.playCollection(
                                            visible,
                                            startingAt: idx,
                                            title: collectionTitle,
                                            listeningSource: listeningSource
                                        )
                                    } catch {
                                        interactions.actionFailure = error.localizedDescription
                                    }
                                }
                            }
                        ) {
                            PlaybackRequestActions(item: item, actions: [.playNext, .addToQueue])
                            TrackOfflineMenuAction(item: item, onError: { interactions.actionFailure = $0 })
                        }
                    }
                }
            }
        }
    }
}
