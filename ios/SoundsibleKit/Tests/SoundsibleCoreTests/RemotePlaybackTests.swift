import Foundation
import SoundsibleContract
import XCTest
@testable import SoundsibleCore

final class RemotePlaybackTests: XCTestCase {
    func testOpaqueFileAndItemRefsUseTheExactResolvedRendition() throws {
        let root = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let data = try Data(contentsOf: root.appendingPathComponent("shared/contracts/api/examples/sync.json"))
        var document = try JSONDecoder().decode(SyncDocument.self, from: data)
        let primary = CollectionSong(
            ref: "item:~opaque", fileRef: "file:~primary", id: "primary-file", title: "Song", artist: "Artist"
        )
        let alternate = CollectionSong(
            ref: "item:~opaque", fileRef: "file:~alternate", id: "alternate-file", title: "Song", artist: "Artist"
        )
        document.items = [primary]
        document.files = [primary, alternate]
        let collection = SyncCollection(document)

        for (ref, expected) in [("file:~alternate", "alternate-file"), ("item:~opaque", "primary-file")] {
            let item = pageItem(ref, itemID: "different-collection-id")
            let track = try XCTUnwrap(RemotePlaybackTrack(item: item, collection: collection))
            XCTAssertEqual(track.id, expected)
            XCTAssertEqual(track.source, .local)
        }

        let captured = PlayableItem(
            id: "different-collection-id", kind: "track", trackID: "alternate-file", title: "Song",
            streamURL: MediaAccess.prefix + "item:~opaque", isPlayable: true
        )
        XCTAssertEqual(RemotePlaybackTrack(item: captured, collection: collection)?.id, "alternate-file")
    }

    func testCatalogVideoAndDescribedRecordingUseDifferentWireShapes() throws {
        let video = pageItem("catalog_track:opaque", keys: ["yt:dQw4w9WgXcQ"])
        let videoTrack = try XCTUnwrap(RemotePlaybackTrack(item: video, collection: nil))
        XCTAssertEqual(videoTrack.id, "dQw4w9WgXcQ")
        XCTAssertEqual(videoTrack.youtubeID, videoTrack.id)
        XCTAssertEqual(videoTrack.source, .preview)
        XCTAssertNil(videoTrack.pendingResolve)

        let described = pageItem("catalog_track:description", keys: ["deez:42"])
        let describedTrack = try XCTUnwrap(RemotePlaybackTrack(item: described, collection: nil))
        XCTAssertEqual(describedTrack.source, .preview)
        XCTAssertEqual(describedTrack.pendingResolve?.catalogItemId, "catalog_track:description")
        XCTAssertEqual(describedTrack.pendingResolve?.artist, "Artist")
        XCTAssertNil(describedTrack.youtubeID)
        XCTAssertNil(RemotePlaybackTrack(item: pageItem("catalog_track:unknown", artist: ""), collection: nil))
        XCTAssertNil(RemotePlaybackTrack(item: pageItem("item:~opaque"), collection: nil))
    }

    func testAcceptsFinalReceiverAnswerWithoutLeakingMediaPath() async throws {
        let transport = StubTransport([
            .init(status: 409, body: Data(#"{"status":"rejected","reason":"needs_gesture"}"#.utf8)),
            .init(status: 504, body: Data(#"{"status":"unreachable","reason":"timeout"}"#.utf8)),
            .init(status: 200, body: Data(#"{"status":"applied","rev":8}"#.utf8)),
        ])
        let station = ServerConnection(baseURL: URL(string: "https://station.example")!, token: "paired")
        let client = SoundsibleClient(transport: transport, tokenStore: InMemoryTokenStore(connection: station))
        let item = PlayableItem(
            id: "collection-id", kind: "track", trackID: "file-id", title: "Song",
            streamURL: "/api/static/stream/file-id?token=private", isPlayable: true
        )
        let track = try XCTUnwrap(RemotePlaybackTrack(item: item, collection: nil))

        let rejected = try await client.playOnDevice("Living Room", track: track, using: station)
        let unreachable = try await client.playOnDevice("Living Room", track: track, using: station)
        let applied = try await client.playOnDevice("Living Room", track: track, using: station)
        XCTAssertEqual(rejected.status, .rejected)
        XCTAssertEqual(rejected.reason, "needs_gesture")
        XCTAssertEqual(unreachable.status, .unreachable)
        XCTAssertEqual(unreachable.reason, "timeout")
        XCTAssertEqual(applied.status, .applied)
        XCTAssertEqual(applied.rev, 8)

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://station.example/api/devices/Living%20Room/commands")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer paired")
        let body = try XCTUnwrap(request.httpBody)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(payload["name"] as? String, "play.tracks")
        let args = try XCTUnwrap(payload["args"] as? [String: Any])
        XCTAssertEqual(args["index"] as? Int, 0)
        let tracks = try XCTUnwrap(args["tracks"] as? [[String: Any]])
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks.first?["id"] as? String, "file-id")
        XCTAssertEqual(tracks.first?["source"] as? String, "local")
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("private"))
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("collection-id"))
    }

    func testDeviceReadUsesOwningInstanceCapabilityAndLegacyOnlineFallback() async throws {
        let transport = StubTransport(json: """
        {"devices":[
          {"device_id":"legacy","socket_active":true},
          {"device_id":"offline","online":false,"socket_active":true,"protocol":1,"commands":["play.tracks"]},
          {"device_id":"transport","online":true,"protocol":1,"commands":["transport.play"]},
          {"device_id":"ready","online":true,"protocol":1,"commands":["play.tracks"]}
        ]}
        """)
        let station = ServerConnection(baseURL: URL(string: "https://station.example")!, token: "paired")
        let client = SoundsibleClient(transport: transport, tokenStore: InMemoryTokenStore(connection: station))
        let devices = try await client.playbackDevices(using: station)

        XCTAssertEqual(devices.map(\.unavailableReason), ["update_required", "offline", "unsupported", nil])
        XCTAssertEqual(transport.requests.first?.url?.path, "/api/devices")
    }

    func testStreamedPodcastUsesAnEnclosureAndNeverTheStationMediaPath() throws {
        let enclosure = "https://feed.example/episode.mp3"
        let ref = "episode:~opaque"
        let item = PlayableItem(
            id: ref, kind: "podcast_episode", title: "Episode", artist: "Show",
            streamURL: MediaAccess.prefix + ref,
            podcastProgressKeys: [["enclosure", enclosure], ["feed", "https://feed.example/rss", "episode-guid"]],
            isPlayable: true
        )
        let track = try XCTUnwrap(RemotePlaybackTrack(item: item, collection: nil))
        XCTAssertEqual(track.id, "episode-guid")
        XCTAssertEqual(track.source, .preview)
        XCTAssertEqual(track.enclosure, enclosure)
        XCTAssertEqual(track.episodeGUID, "episode-guid")
        XCTAssertNil(RemotePlaybackTrack(item: pageItem(ref), collection: nil))
    }

    func testMissingScopeFailsAndAReplacedPairingNeverSends() async throws {
        let transport = StubTransport(status: 403, json: #"{"error":"forbidden"}"#)
        let station = ServerConnection(baseURL: URL(string: "https://station.example")!, token: "old")
        let tokens = InMemoryTokenStore(connection: station)
        let client = SoundsibleClient(transport: transport, tokenStore: tokens)
        let track = try XCTUnwrap(RemotePlaybackTrack(
            item: pageItem("catalog_track:opaque", keys: ["yt:dQw4w9WgXcQ"]), collection: nil
        ))
        do {
            _ = try await client.playOnDevice("speaker", track: track, using: station)
            XCTFail("The station denied the command")
        } catch let error as SoundsibleError {
            XCTAssertEqual(error, .forbidden("forbidden"))
        }
        try tokens.save(ServerConnection(baseURL: station.baseURL, token: "new"))
        do {
            _ = try await client.playOnDevice("speaker", track: track, using: station)
            XCTFail("The old picker cannot use the new pairing")
        } catch is CancellationError {}
        XCTAssertEqual(transport.requests.count, 1)
    }

    private func pageItem(_ ref: Ref, itemID: String? = nil, keys: [String]? = nil, artist: String = "Artist") -> PlayableItem {
        Card(
            ref: ref, title: "Song", subtitle: artist,
            playable: Playable(ref: ref, media: MediaAccess.prefix + ref, itemId: itemID, collectionKeys: keys),
            actions: [.play]
        ).playbackItem!
    }
}
