import AVFoundation
import Foundation
import SoundsibleContract
import SoundsibleCore

extension PlaybackController {
    // MARK: - Starting Playback

    func play(
        items: [PlayableItem],
        startingAt index: Int,
        title: String? = nil,
        from positionSec: Double? = nil,
        shuffled: Bool = false,
        listeningSource: String? = nil,
        autoplayStartPaused: Bool = false
    ) {
        pendingPagePlayback = nil
        guard items.indices.contains(index), items[index].isPlayable else { return }
        dj.stopSilentlyIfActive()
        radio.clear()
        autoplay.reset()
        let playableIndex = items.prefix(index).filter(\.isPlayable).count
        queue.replaceContext(with: items, startingAt: playableIndex, title: title, shuffled: shuffled)
        listening.select(queue.currentOccurrence, source: listeningSource)
        startCurrent(from: positionSec, autoPause: autoplayStartPaused)
    }

    func play(cards: [Card], startingAt index: Int, title: String?, podcastShow: ShowDetails? = nil) async throws {
        guard cards.indices.contains(index), cards[index].playbackItem != nil else { return }
        let items = cards.compactMap { $0.playbackItem(podcastShow: podcastShow) }
        let occurrence = cards[..<index].count { $0.playable != nil }
        try await playCollection(items, startingAt: occurrence, title: title)
    }

    func playCollection(
        _ items: [PlayableItem],
        startingAt index: Int,
        title: String? = nil,
        from positionSec: Double? = nil,
        shuffled: Bool = false,
        listeningSource: String? = nil
    ) async throws {
        guard items.indices.contains(index), let client else { return }
        let intent = UUID()
        pendingPagePlayback = intent
        defer { if pendingPagePlayback == intent { pendingPagePlayback = nil } }
        let resolvedItems = await media.resolve(items)
        guard !Task.isCancelled, pendingPagePlayback == intent else { return }
        if !offline.isAvailableOffline(resolvedItems[index]) {
            let access = try await client.mediaAccess()
            guard !Task.isCancelled, pendingPagePlayback == intent else { return }
            media.update(access)
        }
        play(
            items: resolvedItems,
            startingAt: index,
            title: title,
            from: positionSec,
            shuffled: shuffled,
            listeningSource: listeningSource
        )
    }
}
