import Foundation
import SoundsibleContract
import SoundsibleCore

/// The seams of a DJ route: the analysis kept warm ahead of the decks, the
/// transition refined for the next pair, and the moment each mix begins.
@MainActor
final class DjSeams: PlaybackCollaborator {
    weak var playerRef: PlaybackController?

    private var tasks: [String: Task<Void, Never>] = [:]
    private var refinedTransitionPair: String?

    private var dj: DjController { player.dj }

    func resetTransition() {
        dj.session.transitionPhase = .idle
        dj.session.transitionTargetQueueID = nil
        dj.session.transitionAtSec = nil
    }

    func forgetRefinedTransition() {
        refinedTransitionPair = nil
    }

    func syncWorkRunway() {
        guard dj.session.isActive, let client = player.client, let station = player.connection else { return }
        let future = dj.session.route.dropFirst(max(0, dj.session.currentIndex + 1)).prefix(5).map(\.item.djSourceTrack)
        guard !future.isEmpty else { return }
        let revision = dj.session.revision
        tasks["work"]?.cancel()
        tasks["work"] = Task {
            try? await client.djWork.syncWork(tracks: Array(future), revision: revision, using: station)
        }
    }

    func refineUpcomingTransitionIfNeeded() {
        let player = self.player
        guard dj.session.isActive,
              let outgoingOcc = player.queue.currentOccurrence,
              let incomingOcc = player.queue.nextOccurrence,
              let client = player.client, let station = player.connection else { return }
        let pairKey = "\(outgoingOcc.queueID)->\(incomingOcc.queueID)"
        guard refinedTransitionPair != pairKey else { return }
        refinedTransitionPair = pairKey

        let outgoingKey = outgoingOcc.item.trackID ?? outgoingOcc.item.itemID ?? outgoingOcc.item.id
        tasks["transition"]?.cancel()
        tasks["transition"] = Task { [weak self] in
            do {
                let response = try await client.djWork.transition(
                    from: outgoingOcc.item.djSourceTrack,
                    to: incomingOcc.item.djSourceTrack,
                    using: station
                )
                guard let self, !Task.isCancelled, self.dj.session.isActive,
                      self.player.queue.currentOccurrence?.id == outgoingOcc.id,
                      let idx = self.dj.session.route.firstIndex(where: { $0.queueID == incomingOcc.queueID }) else {
                    return
                }
                self.dj.session.route[idx].proposal = DjTransitionProposal(
                    fromKey: outgoingKey,
                    transition: response.transition
                )
                self.dj.session.route[idx].fromAnalysis = response.analysis.from
                self.dj.session.route[idx].toAnalysis = response.analysis.to
            } catch {
                Log.dj.debug("DJ transition refinement failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func triggerMixIfNeeded(at positionSec: Double) {
        let player = self.player
        guard dj.session.isActive,
              !player.crossfader.isCrossfading, !player.decks.isFading, player.isPlaying, player.repeatMode != .one,
              let outgoingOcc = player.queue.currentOccurrence,
              let incomingOcc = player.queue.nextOccurrence,
              incomingOcc.item.kind != "podcast_episode",
              let duration = player.durationSec, duration > 4.0 else {
            return
        }
        let outgoingKey = outgoingOcc.item.trackID ?? outgoingOcc.item.itemID ?? outgoingOcc.item.id
        let entry = dj.session.route.first { $0.queueID == incomingOcc.queueID }
        guard let resolved = DjPlanPolicy.resolve(
            fromKey: outgoingKey,
            durationSec: duration,
            proposal: entry?.proposal,
            mixing: dj.session.mixing
        ) else {
            return
        }

        dj.session.transitionTargetQueueID = incomingOcc.queueID
        dj.session.transitionAtSec = resolved.outCueSec

        if dj.session.mixing && resolved.outRate != 1.0 && positionSec >= resolved.rampStartSec {
            let ramped = Float(resolved.outRate * Double(player.preferences.musicSpeed))
            player.decks.setPlaybackRate(ramped, isPodcast: false)
        }

        guard positionSec >= resolved.outCueSec else { return }
        guard resolved.overlapSec > 0 else {
            // Direct cut: let AVPlayer finish outgoing track naturally and advance in `onPlaybackEnded`.
            return
        }
        guard let asset = player.media.asset(for: incomingOcc.item) else { return }
        player.crossfader.beginDjMix(to: incomingOcc, asset: asset, plan: resolved)
    }

    func cancelTasks() {
        for (_, task) in tasks {
            task.cancel()
        }
        tasks.removeAll()
    }
}
