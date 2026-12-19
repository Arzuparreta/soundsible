import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct DjTrackActions: View {
    let item: PlayableItem
    var fromCurrent: Bool = false
    let onError: (String) -> Void

    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var player

    var body: some View {
        if model.session.canUseDj, item.kind != "podcast_episode" {
            if fromCurrent {
                Button {
                    Task {
                        do { try await player.dj.startFromCurrent() }
                        catch { onError(error.localizedDescription) }
                    }
                } label: {
                    Label(StationMessages.main("musicExplorer.startDjFromCurrent"), systemImage: "wand.and.stars")
                }
            } else {
                Button {
                    Task {
                        do { try await player.dj.start(tracks: [item], label: item.title) }
                        catch { onError(error.localizedDescription) }
                    }
                } label: {
                    Label(StationMessages.main("musicExplorer.startDjFromSong"), systemImage: "wand.and.stars")
                }
                if player.dj.session.isActive {
                    Button {
                        Task {
                            do { try await player.dj.route.place(tracks: [item], beforeQueueID: nil) }
                            catch { onError(error.localizedDescription) }
                        }
                    } label: {
                        Label(StationMessages.main("autoMode.route.add"), systemImage: "plus.square.on.square")
                    }
                }
            }
        }
    }
}

struct StartRadioAction: View {
    let item: PlayableItem
    let onError: (String) -> Void

    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var player

    var body: some View {
        if model.session.capabilities.contains(.radio), item.radioRef != nil {
            Button {
                Task {
                    do { try await player.radio.start(from: item) }
                    catch { onError(error.localizedDescription) }
                }
            } label: {
                Label(StationMessages.shell("nowPlaying.radioQueue"), systemImage: "dot.radiowaves.left.and.right")
            }
        }
    }
}
