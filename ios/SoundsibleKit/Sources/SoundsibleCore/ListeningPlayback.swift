import Foundation
import SoundsibleContract

/// Recording evidence furnished by a Page, plan or Sync row. Older cached
/// rows can still report their known track ID and display credit.
public struct ListeningEvidence: Codable, Equatable, Sendable {
    public let youtubeID: String?
    public let deezerID: String?
    public let deezerArtistID: String?
    public let isrc: String?
    public let mbid: String?
    public let podcastFeedID: String?
    public let podcastEpisodeID: String?

    public init(
        youtubeID: String? = nil, deezerID: String? = nil, deezerArtistID: String? = nil,
        isrc: String? = nil, mbid: String? = nil, podcastFeedID: String? = nil, podcastEpisodeID: String? = nil
    ) {
        self.youtubeID = youtubeID
        self.deezerID = deezerID
        self.deezerArtistID = deezerArtistID
        self.isrc = isrc
        self.mbid = mbid
        self.podcastFeedID = podcastFeedID
        self.podcastEpisodeID = podcastEpisodeID
    }
}

public extension PlayableItem {
    func listeningPayload(source: String, localTrackID: String? = nil) -> ListeningEventPayload {
        let podcast = kind == "podcast_episode"
        // A saved copy from another recording can fulfil an item. Only claim
        // the file ID when the row's recording evidence may describe a different file.
        let evidence = podcast || localTrackID == nil || localTrackID == trackID ? listeningEvidence : nil
        return ListeningEventPayload(
            mediaType: podcast ? .podcastEpisode : .musicTrack,
            trackId: podcast ? nil : (localTrackID ?? trackID),
            title: title, artist: artist, album: album.isEmpty ? nil : album, source: source,
            youtubeId: podcast ? nil : evidence?.youtubeID,
            deezerId: podcast ? nil : evidence?.deezerID,
            deezerArtistId: podcast ? nil : evidence?.deezerArtistID,
            isrc: podcast ? nil : evidence?.isrc, mbid: podcast ? nil : evidence?.mbid,
            podcastFeedId: podcast ? evidence?.podcastFeedID : nil,
            podcastEpisodeId: podcast ? evidence?.podcastEpisodeID : nil,
            podcastShowTitle: podcast ? artist : nil
        )
    }

    var defaultListeningSource: String {
        id.hasPrefix("catalog_track:") ? "preview" : "library"
    }
}

/// One audible playback occurrence, including both sides of a fade. Its
/// samples use the selected item's clock and a monotonic wall-time reading.
public struct ListeningPlayback: Sendable {
    private struct Sample: Sendable {
        let position: Double
        let instant: ContinuousClock.Instant
    }

    public let payload: ListeningEventPayload
    private let id: UUID
    private var previous: Sample?
    private var listenedSeconds = 0.0
    private var reportedListen = false
    private var ended = false
    private var reportedOutcome = false
    private var wasAudible = false
    private var advancedSinceDiscontinuity = false

    public init(payload: ListeningEventPayload, id: UUID) {
        self.payload = payload
        self.id = id
    }

    /// Keep the tally across a pause or seek, dropping the old clock baseline.
    public mutating func discontinuity() {
        previous = nil
        advancedSinceDiscontinuity = false
    }

    public mutating func failed() {
        discontinuity()
        wasAudible = false
    }

    public mutating func sample(
        position: Double, duration: Double, audible: Bool, instant: ContinuousClock.Instant = .now
    ) -> (ListeningEvent, ListeningEventPayload)? {
        guard !ended else { return nil }
        guard audible, position.isFinite, position >= 0 else {
            // A tick from a paused or stalled AVPlayer cannot bridge a gap.
            previous = nil
            return nil
        }
        let last = previous
        previous = Sample(position: position, instant: instant)
        wasAudible = true
        guard let last else { return nil }
        let delta = ListeningPolicy.forwardDelta(previous: last.position, position: position)
        // The player runs at 1x. Allow callback scheduling jitter, while
        // rejecting position jumps faster than this deck could have played.
        let elapsed = Double(last.instant.duration(to: instant) / .microseconds(1)) / 1_000_000
        guard delta > 0 else {
            if position != last.position { advancedSinceDiscontinuity = false }
            return nil
        }
        guard elapsed >= 0, delta <= elapsed + 0.25 else {
            advancedSinceDiscontinuity = false
            return nil
        }

        advancedSinceDiscontinuity = true
        listenedSeconds += delta
        guard !reportedListen, let event = ListeningPolicy.listened(podcast: podcast, seconds: listenedSeconds) else {
            return nil
        }
        reportedListen = true
        return (event, measuredPayload(duration: duration))
    }

    public mutating func finish(
        duration: Double, skipped: Bool
    ) -> (ListeningEvent, ListeningEventPayload)? {
        guard !ended else { return nil }
        if !skipped { ended = true }
        guard !reportedOutcome, wasAudible, skipped || advancedSinceDiscontinuity,
              let event = ListeningPolicy.outcome(
                podcast: podcast, source: payload.source, seconds: listenedSeconds,
                duration: duration, skipped: skipped
              ) else { return nil }
        reportedOutcome = true
        return (event, measuredPayload(duration: duration))
    }

    private var podcast: Bool { payload.mediaType == .podcastEpisode }

    private func measuredPayload(duration: Double) -> ListeningEventPayload {
        var result = payload
        result.playSessionId = id.uuidString
        result.listenedSec = Int(exactly: listenedSeconds.rounded())
        if duration.isFinite, duration.rounded() >= 1 {
            result.durationSec = Int(exactly: duration.rounded())
        }
        return result
    }
}
