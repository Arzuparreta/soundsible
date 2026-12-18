import AVFoundation
import Foundation
import SoundsibleContract
import SoundsibleCore

/// Reports listening events for the verified account: one run per occurrence
/// the decks play, sampled while audible and finished when it ends or is skipped.
@MainActor
@Observable
final class ListeningReporter: PlaybackCollaborator {
    struct Run {
        let id: UUID
        let occurrenceID: UUID
        let duration: Double
        var playback: ListeningPlayback
    }

    @ObservationIgnored weak var playerRef: PlaybackController?

    /// The verified account listening events are reported for, if any.
    private(set) var account: String?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var runs: [UUID: Run] = [:]
    /// A run whose media failed, reused when the same occurrence is retried.
    @ObservationIgnored private var retryRun: Run?
    /// The source the listener chose the current context from.
    @ObservationIgnored private var selection: (occurrenceID: UUID, source: String)?

    func configure(account: String?) {
        guard self.account != account else { return }
        self.account = account
        generation = UUID()
        runs.removeAll()
        retryRun = nil
    }

    func select(_ occurrence: QueueOccurrence?, source: String?) {
        selection = occurrence.flatMap { occurrence in
            source.map { (occurrence.id, $0) }
        }
    }

    func clearPlayback() {
        retryRun = nil
        selection = nil
    }

    func keepRetry(for occurrenceID: UUID) {
        if retryRun?.occurrenceID != occurrenceID { retryRun = nil }
    }

    func clearRetry() {
        retryRun = nil
    }

    func recordSearchSelection(_ item: PlayableItem) {
        guard item.kind != "podcast_episode",
              !item.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        send(.musicSearchPlayed, item.listeningPayload(source: "search"))
    }

    private func send(_ event: ListeningEvent, _ payload: ListeningEventPayload) {
        guard let account, let station = player.connection, let client = player.client else { return }
        let generation = self.generation
        let request = ListeningEventRequest(accountId: account, event: event, payload: payload)
        Task { [weak self] in
            guard self?.generation == generation else { return }
            _ = try? await client.recordListeningEvent(request, using: station)
        }
    }

    func makeRun(for occurrence: QueueOccurrence, asset: AVAsset?) -> Run? {
        guard account != nil else { return nil }
        let offline = player.offline
        let item = occurrence.item
        let source = (occurrence.djRouteKind != nil ? "auto_mode" : nil)
            ?? occurrence.generatedBy?.rawValue
            ?? (selection?.occurrenceID == occurrence.id ? selection?.source : nil)
            ?? item.defaultListeningSource
        let file = (asset as? AVURLAsset).flatMap { asset in
            offline.heldTrackID(for: item).flatMap { offline.localURL(for: $0) == asset.url ? $0 : nil }
        }
        let payload = item.listeningPayload(source: source, localTrackID: file)
        if let retryRun, retryRun.occurrenceID == occurrence.id,
           retryRun.playback.payload == payload {
            return retryRun
        }
        let id = UUID()
        return Run(
            id: id,
            occurrenceID: occurrence.id,
            duration: item.durationSec.map(Double.init) ?? 0,
            playback: ListeningPlayback(payload: payload, id: id)
        )
    }

    func register(_ run: Run?) {
        if let run { runs[run.id] = run }
    }

    func finish(id: UUID, duration: Double?, skipped: Bool) {
        let total = duration ?? runs[id]?.duration ?? 0
        guard let result = runs[id]?.playback.finish(duration: total, skipped: skipped) else { return }
        send(result.0, result.1)
    }

    func resetClock() {
        guard let id = player.decks.activeListeningID else { return }
        runs[id]?.playback.discontinuity()
    }

    func wire(_ decks: DualDeckPlayer) {
        decks.onListeningSample = { [weak self] id, position, duration, audible in
            guard let self else { return }
            let total = duration ?? self.runs[id]?.duration ?? 0
            guard let result = self.runs[id]?.playback.sample(
                position: position, duration: total, audible: audible
            ) else { return }
            self.send(result.0, result.1)
        }
        decks.onListeningEnded = { [weak self] id, duration in
            self?.finish(id: id, duration: duration, skipped: false)
        }
        decks.onListeningFailed = { [weak self] id in
            guard let self, var run = self.runs.removeValue(forKey: id) else { return }
            run.playback.failed()
            if self.playerRef?.decks.activeListeningID == id { self.retryRun = run }
        }
        decks.onListeningRetired = { [weak self] id in
            self?.runs.removeValue(forKey: id)
        }
    }
}
