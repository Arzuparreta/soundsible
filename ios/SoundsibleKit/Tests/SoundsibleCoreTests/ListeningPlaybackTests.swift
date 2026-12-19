import Foundation
import SoundsibleContract
import SoundsibleCore
import XCTest

final class ListeningPlaybackTests: XCTestCase {
    private struct Vector: Decodable {
        let source: String
        let seconds: Double
        let duration: Double
        let skipped: Bool
        let podcast: Bool
        let listen: ListeningEvent?
        let outcome: ListeningEvent?
    }

    private let song = PlayableItem(
        id: "shelf-1", kind: "music", trackID: "file-1", title: "Green Onions", artist: "Booker T. & the M.G.'s",
        durationSec: 180, listeningEvidence: ListeningEvidence(youtubeID: "0oox9bJaGJ8"), isPlayable: true
    )

    func testSharedPolicyVectors() throws {
        let root = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let vectors = try JSONDecoder().decode([Vector].self, from: Data(
            contentsOf: root.appendingPathComponent("shared/contracts/program/listening-vectors.json")
        ))
        for vector in vectors {
            XCTAssertEqual(ListeningPolicy.listened(podcast: vector.podcast, seconds: vector.seconds), vector.listen)
            XCTAssertEqual(ListeningPolicy.outcome(
                podcast: vector.podcast, source: vector.source, seconds: vector.seconds,
                duration: vector.duration, skipped: vector.skipped
            ), vector.outcome)
        }
    }

    func testForwardAudioExcludesSeeksPausesAndDelayedCallbacks() {
        let initial = ContinuousClock.now
        var playback = ListeningPlayback(payload: song.listeningPayload(source: "library"), id: UUID())
        for tick in 0...58 {
            XCTAssertNil(playback.sample(
                position: Double(tick) / 2, duration: 180, audible: true, instant: initial + .milliseconds(tick * 500)
            ))
        }

        // Fast-forward, with a stale tick from the old timeline immediately before a pause.
        playback.discontinuity()
        XCTAssertNil(playback.sample(position: 120, duration: 180, audible: false, instant: initial + .seconds(30)))
        XCTAssertNil(playback.sample(position: 121, duration: 180, audible: true, instant: initial + .seconds(31)))
        XCTAssertNil(playback.sample(position: 125, duration: 180, audible: true, instant: initial + .seconds(35)))
        XCTAssertNil(playback.sample(position: 128, duration: 180, audible: true, instant: initial + .seconds(36)))
        XCTAssertNil(playback.sample(position: 128.5, duration: 180, audible: true, instant: initial + .milliseconds(36_500)))
        // An early-skip check that doesn't qualify cannot end an occurrence.
        XCTAssertNil(playback.finish(duration: 180, skipped: true))
        let signal = playback.sample(position: 129, duration: 180, audible: true, instant: initial + .seconds(37))
        XCTAssertEqual(signal?.0, .musicPlayed30s)
        XCTAssertEqual(signal?.1.listenedSec, 30)
        XCTAssertNil(playback.sample(position: 129.5, duration: 180, audible: true, instant: initial + .milliseconds(37_500)))
    }

    func testSameRecordingCanPlayOnBothDecksWithoutSharingAnOutcome() {
        let initial = ContinuousClock.now
        let first = UUID()
        let second = UUID()
        var outgoing = ListeningPlayback(payload: song.listeningPayload(source: "radio"), id: first)
        var incoming = ListeningPlayback(payload: song.listeningPayload(source: "library"), id: second)
        for t in 0...180 {
            _ = outgoing.sample(position: Double(t), duration: 180, audible: true, instant: initial + .seconds(t))
            if t >= 175 {
                _ = incoming.sample(position: Double(t - 175), duration: 180, audible: true,
                                    instant: initial + .seconds(t))
            }
        }
        let natural = outgoing.finish(duration: 180, skipped: false)
        XCTAssertEqual(natural?.0, .musicGeneratedCompleted)
        XCTAssertEqual(natural?.1.playSessionId, first.uuidString)
        XCTAssertNil(outgoing.finish(duration: 180, skipped: true))
        let skip = incoming.finish(duration: 180, skipped: true)
        XCTAssertEqual(skip?.0, .musicPlaySkippedEarly)
        XCTAssertEqual(skip?.1.playSessionId, second.uuidString)
        XCTAssertEqual(skip?.1.listenedSec, 5)
    }

    func testFailureAndSeekToEndAreNotCompletions() {
        let initial = ContinuousClock.now
        var playback = ListeningPlayback(payload: song.listeningPayload(source: "autoplay"), id: UUID())
        XCTAssertNil(playback.sample(position: 0, duration: 180, audible: false, instant: initial))
        for t in 0...65 {
            _ = playback.sample(position: Double(t), duration: 180, audible: true, instant: initial + .seconds(t))
        }
        var failed = playback
        failed.failed()
        XCTAssertNil(failed.finish(duration: 180, skipped: false))
        playback.discontinuity()
        _ = playback.sample(position: 180, duration: 180, audible: true, instant: initial + .seconds(66))
        XCTAssertNil(playback.finish(duration: 180, skipped: false))
    }

    func testEvidenceDescribesTheSelectedRecordingAndPodcastEpisode() throws {
        var card = Card(ref: "catalog_track:opaque", title: "Song", subtitle: "Artist",
                        playable: Playable(ref: "catalog_track:opaque", media: "/api/v1/media/catalog_track:opaque",
                                           collectionKeys: ["deezer:300", "isrc:GBAYE0601690"]),
                        actions: [.play], catalog: CatalogCardDetails(album: "Album", recordingAmbiguous: true))
        let catalog = try XCTUnwrap(card.playbackItem).listeningPayload(source: "search")
        XCTAssertNil(catalog.trackId)
        XCTAssertNil(catalog.youtubeId)
        XCTAssertEqual(catalog.deezerId, "300")
        XCTAssertEqual(catalog.isrc, "GBAYE0601690")
        XCTAssertEqual(catalog.album, "Album")

        let substituted = song.listeningPayload(source: "library", localTrackID: "file-2")
        XCTAssertEqual(substituted.trackId, "file-2")
        XCTAssertNil(substituted.youtubeId)

        card = Card(ref: "episode:opaque", title: "Episode 5", subtitle: "Show",
                    playable: Playable(ref: "episode:opaque", media: "/api/v1/media/episode:opaque"),
                    actions: [.play], episode: EpisodeDetails(guid: "episode-5"))
        let episode = try XCTUnwrap(card.playbackItem(
            podcastShow: ShowDetails(feed: "https://example.test/rss", subscriptionId: "feed-1")
        )).listeningPayload(source: "library")
        XCTAssertEqual(episode.mediaType, .podcastEpisode)
        XCTAssertEqual(episode.podcastFeedId, "feed-1")
        XCTAssertEqual(episode.podcastEpisodeId, "episode-5")
    }
}
