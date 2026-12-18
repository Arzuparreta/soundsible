import Foundation
import SoundsibleContract
import SoundsibleCore

/// A Radio seeded from one track: the station plans a generated runway after
/// it and this program keeps that runway topped up.
@MainActor
@Observable
final class RadioProgram: PlaybackCollaborator {
    @ObservationIgnored weak var playerRef: PlaybackController?

    private(set) var seed: PlayableItem?
    @ObservationIgnored private var refillTask: Task<Void, Never>?
    /// Playback ended with nothing queued; the next runway starts it again.
    @ObservationIgnored var waiting = false

    var isPlanning: Bool { refillTask != nil }

    func start(from seed: PlayableItem) async throws {
        let player = self.player
        guard let ref = seed.radioRef, let client = player.client else { return }
        player.dj.stopSilentlyIfActive()
        let intent = UUID()
        player.pendingPagePlayback = intent
        defer { if player.pendingPagePlayback == intent { player.pendingPagePlayback = nil } }
        let access = try await client.mediaAccess()
        guard !Task.isCancelled, player.pendingPagePlayback == intent else { return }
        player.media.update(access)
        if player.current?.radioRef != ref {
            player.play(items: [seed], startingAt: 0)
        } else {
            clear()
        }
        player.autoplay.reset()
        player.autoplay.overrideForRadio()
        player.queue.replaceGenerated(with: [])
        player.queue.removeContext()
        self.seed = seed
        player.queueDidChange()
        refillWhenNeeded()
    }

    func stop() {
        guard seed != nil else { return }
        player.pendingPagePlayback = nil
        clear()
        player.queue.replaceGenerated(with: [])
        player.queueDidChange()
    }

    func clear() {
        seed = nil
        refillTask?.cancel()
        refillTask = nil
        waiting = false
    }

    /// Restores the seed of a Radio session imported from another device.
    func restore(seed: PlayableItem) {
        self.seed = seed
    }

    func refillWhenNeeded() {
        let player = self.player
        guard !player.dj.isActive,
              refillTask == nil,
              let client = player.client,
              let ref = seed?.radioRef,
              player.queue.upcoming.count(where: { $0.lane == .generated }) < 3 else {
            return
        }
        let excluded = player.queue.planningExclusions
        refillTask = Task { [weak self] in
            do {
                let result = try await client.sendCommand(
                    .plan, CommandRequest(ref: ref, intent: .radio, exclude: excluded)
                )
                guard let self, !Task.isCancelled, self.seed?.radioRef == ref else { return }
                self.refillTask = nil
                var existing = Set(self.player.queue.planningExclusions)
                let runway = (result.plan?.items ?? []).compactMap(\.playbackItem).filter {
                    if let ref = $0.radioRef { return existing.insert(ref).inserted }
                    return false
                }
                guard !runway.isEmpty else {
                    self.clear()
                    self.player.playbackError = "No more songs are available for this Radio."
                    return
                }
                self.player.queue.appendGenerated(runway)
                self.player.queueDidChange()
            } catch {
                guard let self, !Task.isCancelled, self.seed?.radioRef == ref else { return }
                Log.playback.error("Radio planning failed: \(error.localizedDescription, privacy: .public)")
                self.player.playbackError = "Could not load more songs for Radio."
                self.clear()
            }
        }
    }
}
