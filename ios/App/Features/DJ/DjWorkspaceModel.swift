import Foundation
import SoundsibleContract
import SoundsibleCore

/// What the DJ screens show beyond the session itself: the source picker and
/// the last source error. The session lives in `DjController`; the engine
/// plans and the device executes.
@MainActor
@Observable
final class DjWorkspaceModel {
    var showsSourcePicker = false
    var sourceError: String?

    func startFromCurrent(_ player: PlaybackController) {
        Task {
            do {
                try await player.dj.startFromCurrent()
                sourceError = nil
            } catch {
                sourceError = error.localizedDescription
            }
        }
    }

    /// Adds a reference to the running session, or starts one from it.
    func pick(tracks: [PlayableItem], label: String, player: PlaybackController) async {
        do {
            if player.dj.session.isActive {
                try await player.dj.addSource(tracks: tracks, label: label)
            } else {
                try await player.dj.start(tracks: tracks, label: label)
            }
            sourceError = nil
        } catch {
            sourceError = error.localizedDescription
        }
    }

    func remove(source id: String, player: PlaybackController) {
        Task {
            do { try await player.dj.removeSource(id: id) }
            catch { sourceError = error.localizedDescription }
        }
    }
}

/// The booth: what plays now and what the route holds next.
struct DjBooth: Equatable {
    let now: DjRouteEntry?
    let next: DjRouteEntry?
    let isMixing: Bool

    init(session: DjSessionState) {
        let index = session.currentIndex
        now = session.route.indices.contains(index) ? session.route[index] : nil
        let nextIndex = index + 1
        next = index >= 0 && session.route.indices.contains(nextIndex) ? session.route[nextIndex] : nil
        isMixing = session.transitionPhase == .mixing
    }
}
