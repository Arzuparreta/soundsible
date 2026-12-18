import AVFoundation
import Foundation
import SoundsibleContract
import SoundsibleCore

extension PlayerModel {
    func configureListening(account: String?) {
        guard listeningAccount != account else { return }
        listeningAccount = account
        listeningGeneration = UUID()
        listeningRuns.removeAll()
        retryListeningRun = nil
    }

    func recordSearchSelection(_ item: PlayableItem) {
        guard item.kind != "podcast_episode",
              !item.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        sendListening(.musicSearchPlayed, item.listeningPayload(source: "search"))
    }

    func sendListening(_ event: ListeningEvent, _ payload: ListeningEventPayload) {
        guard let account = listeningAccount, let station = connection, let client else { return }
        let generation = listeningGeneration
        let request = ListeningEventRequest(accountId: account, event: event, payload: payload)
        Task { [weak self] in
            guard self?.listeningGeneration == generation else { return }
            _ = try? await client.recordListeningEvent(request, using: station)
        }
    }

    func listeningRun(for occurrence: QueueOccurrence, asset: AVAsset?) -> ListeningRun? {
        guard listeningAccount != nil else { return nil }
        let item = occurrence.item
        let source = (occurrence.djRouteKind != nil ? "auto_mode" : nil)
            ?? occurrence.generatedBy?.rawValue
            ?? (listeningSelection?.occurrenceID == occurrence.id ? listeningSelection?.source : nil)
            ?? item.defaultListeningSource
        let file = (asset as? AVURLAsset).flatMap { asset in
            offline.heldTrackID(for: item).flatMap { offline.localURL(for: $0) == asset.url ? $0 : nil }
        }
        let payload = item.listeningPayload(source: source, localTrackID: file)
        if let retryListeningRun, retryListeningRun.occurrenceID == occurrence.id,
           retryListeningRun.playback.payload == payload {
            return retryListeningRun
        }
        let id = UUID()
        return ListeningRun(
            id: id,
            occurrenceID: occurrence.id,
            duration: item.durationSec.map(Double.init) ?? 0,
            playback: ListeningPlayback(payload: payload, id: id)
        )
    }

    func finishListening(id: UUID, duration: Double?, skipped: Bool) {
        let total = duration ?? listeningRuns[id]?.duration ?? 0
        guard let result = listeningRuns[id]?.playback.finish(duration: total, skipped: skipped) else { return }
        sendListening(result.0, result.1)
    }

    func resetListeningClock() {
        guard let id = decks.activeListeningID else { return }
        listeningRuns[id]?.playback.discontinuity()
    }
}
