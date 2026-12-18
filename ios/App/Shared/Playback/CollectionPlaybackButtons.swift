import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct CollectionPlaybackButtons: View {
    let items: [PlayableItem]
    let title: String
    var showsShuffle: Bool = true
    var showsDj: Bool = true
    var djButtonTitle: String = StationMessages.main("autoMode.startDj")
    var playOverride: (@MainActor ([PlayableItem], Int, Bool) async throws -> Void)? = nil
    let onError: (String) -> Void

    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var player

    private var playableItems: [PlayableItem] {
        items.filter(\.isPlayable)
    }

    var body: some View {
        let tracks = playableItems
        if !tracks.isEmpty {
            ActionButton(StationMessages.shell("common.play"), systemImage: "play.fill", tone: .primary) {
                model.haptics.impact(.light)
                Task {
                    do {
                        if let playOverride {
                            try await playOverride(tracks, 0, false)
                        } else {
                            try await player.playCollection(tracks, startingAt: 0, title: title)
                        }
                    } catch {
                        onError(error.localizedDescription)
                    }
                }
            }
            if showsShuffle {
                ActionButton(StationMessages.shell("nowPlaying.shuffle"), systemImage: "shuffle") {
                    model.haptics.impact(.light)
                    let idx = tracks.indices.randomElement() ?? 0
                    Task {
                        do {
                            if let playOverride {
                                try await playOverride(tracks, idx, true)
                            } else {
                                try await player.playCollection(tracks, startingAt: idx, title: title, shuffled: true)
                            }
                        } catch {
                            onError(error.localizedDescription)
                        }
                    }
                }
            }
            if showsDj && model.session.canUseDj {
                ActionButton(djButtonTitle, systemImage: "wand.and.stars") {
                    model.haptics.impact(.medium)
                    Task {
                        do { try await player.dj.start(tracks: tracks, label: title) }
                        catch { onError(error.localizedDescription) }
                    }
                }
            }
        }
    }
}

struct CollectionPlaybackActionBar: View {
    let items: [PlayableItem]
    let title: String
    var showsShuffle: Bool = true
    var showsDj: Bool = true
    var djButtonTitle: String = StationMessages.main("autoMode.startDj")
    var playOverride: (@MainActor ([PlayableItem], Int, Bool) async throws -> Void)? = nil
    let onError: (String) -> Void

    var body: some View {
        ActionBar {
            CollectionPlaybackButtons(
                items: items,
                title: title,
                showsShuffle: showsShuffle,
                showsDj: showsDj,
                djButtonTitle: djButtonTitle,
                playOverride: playOverride,
                onError: onError
            )
        }
    }
}
