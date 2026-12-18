import Foundation
import XCTest
@testable import SoundsibleCore

final class PodcastProgressTests: XCTestCase {
    func testProgressFollowsEpisodeAcrossSourcesAndReopening() throws {
        let suite = "PodcastProgressTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let streamed = PlayableItem(
            id: "episode:streamed", kind: "podcast_episode", title: "Episode",
            podcastProgressKeys: PodcastProgressStore.episodeKeys(
                enclosure: "https://example.com/audio", feed: "https://example.com/feed",
                subscription: "subscription", guid: "episode"
            )
        )
        let downloaded = PlayableItem(
            id: "downloaded", kind: "podcast_episode", title: "Episode",
            podcastProgressKeys: PodcastProgressStore.episodeKeys(
                enclosure: nil, feed: nil, subscription: "subscription", guid: "episode"
            )
        )
        let store = PodcastProgressStore(defaults: defaults)
        store.save(streamed, owner: "alice", position: 72, duration: 200, completed: false)
        let reopened = PodcastProgressStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        XCTAssertEqual(reopened.position(for: downloaded, owner: "alice"), 72)
        XCTAssertEqual(reopened.position(for: downloaded, owner: "bob"), 0)

        reopened.save(downloaded, owner: "alice", position: 200, duration: 200, completed: false)
        XCTAssertEqual(store.position(for: streamed, owner: "alice"), 0)
        reopened.save(downloaded, owner: "alice", position: 21, duration: 200, completed: false)
        XCTAssertEqual(store.position(for: streamed, owner: "alice"), 21)
        reopened.save(downloaded, owner: "alice", position: 195, duration: 0, completed: true)
        XCTAssertEqual(store.position(for: streamed, owner: "alice"), 0)
    }
}
