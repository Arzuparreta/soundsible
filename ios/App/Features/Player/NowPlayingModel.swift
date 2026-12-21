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

    enum ActiveSheet: Identifiable {
        case connect
        case djWorkspace

        var id: Self { self }
    }

    var panel: Panel
    var activeSheet: ActiveSheet?
    /// Whether the stage's scrolling content sits at its top, where a downward
    /// drag closes the player instead of scrolling (`ReportsNowPlayingScrollTop`).
    var contentAtTop = true

    init(panel: Panel = .stage) {
        self.panel = panel
    }

    /// Opens a panel, or returns to the stage when it is already open.
    func toggle(_ target: Panel) {
        panel = panel == target ? .stage : target
    }

    /// Switches between Normal and DJ immediately on tap, falling back to the
    /// source picker when nothing playable can seed a session.
    func setDj(_ enabled: Bool, player: PlaybackController, onError: @escaping (String) -> Void) {
        if enabled {
            guard !player.dj.isActive else { return }
            guard player.current != nil, !player.isPodcast else {
                activeSheet = .djWorkspace
                return
            }
            panel = .stage
            guard let pending = player.dj.beginStartingFromCurrent() else {
                activeSheet = .djWorkspace
                return
            }
            Task {
                do { try await player.dj.finishStartingFromCurrent(pending) }
                catch is CancellationError { return }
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
