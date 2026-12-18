import Foundation

/// What the Now Playing surface is showing: which panel sits inside it and
/// which sheets are open. Playback state stays in `PlaybackController`.
@MainActor
@Observable
final class NowPlayingModel {
    enum Panel: Equatable {
        case stage
        case lyrics
        case queue
    }

    var panel: Panel
    var showsConnect = false
    var showsDjWorkspace = false

    init(panel: Panel = .stage) {
        self.panel = panel
    }

    /// Opens a panel, or returns to the stage when it is already open.
    func toggle(_ target: Panel) {
        panel = panel == target ? .stage : target
    }

    /// The Normal / DJ switch: DJ starts from the current track as before, and
    /// falls back to the workspace's source picker when nothing can seed it.
    func setDj(_ enabled: Bool, player: PlaybackController, onError: @escaping (String) -> Void) {
        if enabled {
            guard !player.dj.isActive else { return }
            guard player.current != nil, !player.isPodcast else {
                showsDjWorkspace = true
                return
            }
            panel = .stage
            Task {
                do { try await player.dj.startFromCurrent() }
                catch { onError(error.localizedDescription) }
            }
        } else {
            player.dj.stop()
        }
    }

    /// The SF Symbol the podcast skip buttons use: only some intervals have one.
    static func skipSymbol(forward: Bool, seconds: Int) -> String {
        let prefix = forward ? "goforward" : "gobackward"
        switch seconds {
        case 5, 10, 15, 30, 45, 60, 75, 90:
            return "\(prefix).\(seconds)"
        default:
            return prefix
        }
    }
}
