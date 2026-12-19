import Foundation
import SoundsibleContract
import XCTest
@testable import SoundsibleCore

final class TrackShareTests: XCTestCase {
    func testCatalogPreviewSharesOnlyThePublicCapsule() throws {
        let playable = Playable(
            ref: "catalog_track:opaque", media: "/api/v1/media/private-token",
            collectionKeys: ["yt:dQw4w9WgXcQ"], duration: 213.5
        )
        let item = try XCTUnwrap(Card(
            ref: playable.ref, title: "\u{feff}Canción del año ", subtitle: "Björk",
            artwork: "https://private-station/artwork?token=secret",
            playable: playable, actions: [.play], catalog: CatalogCardDetails(
                album: "Álbum 日本", externalIds: ["youtube_id": .string("9bZkp7q19f0")]
            )
        ).playbackItem)

        let url = try XCTUnwrap(item.trackShareURL(in: nil))
        XCTAssertEqual(url.host, "arzuparreta.github.io")
        XCTAssertEqual(url.path, "/soundsible.github.io/open")
        XCTAssertNil(url.query)
        let capsule = try payload(url)
        XCTAssertEqual(Set(capsule.keys), ["v", "kind", "yt", "title", "artist", "album", "duration"])
        XCTAssertEqual(capsule["v"] as? Int, 1)
        XCTAssertEqual(capsule["kind"] as? String, "music")
        XCTAssertEqual(capsule["yt"] as? String, "dQw4w9WgXcQ")
        XCTAssertEqual(capsule["title"] as? String, "Canción del año")
        XCTAssertEqual(capsule["artist"] as? String, "Björk")
        XCTAssertEqual(capsule["album"] as? String, "Álbum 日本")
        XCTAssertEqual(capsule["duration"] as? Double, 213.5)

        let cached = try JSONDecoder().decode(PlayableItem.self, from: JSONEncoder().encode(item))
        XCTAssertEqual(try payload(XCTUnwrap(cached.trackShareURL(in: nil)))["yt"] as? String, "dQw4w9WgXcQ")
    }

    func testSyncSourceIdentityAndExactOfflineRendition() throws {
        let sync = try JSONDecoder().decode(SyncDocument.self, from: Data(#"""
        {
          "items": [
            {"ref":"item:song","id":"dQw4w9WgXcQ","item_id":"song","source":"preview","title":"Song","artist":"Artist","youtube_id":"9bZkp7q19f0"},
            {"ref":"item:unavailable","id":"absent","title":"Absent","artist":"","youtube_id":"9bZkp7q19f0","unavailable":true},
            {"ref":"item:episode","id":"podcast","title":"Episode","artist":"","youtube_id":"9bZkp7q19f0","podcast_episode_guid":"guid"}
          ],
          "files": [
            {"ref":"item:song","file_ref":"file:copy","id":"copy","title":"Copied song","artist":"Artist","youtube_id":"9bZkp7q19f0"},
            {"ref":"item:song","file_ref":"file:local","id":"local","title":"Local file","artist":"Artist"}
          ],
          "v": 1, "cursor": "", "revision": 1, "library_revision": 1,
          "saved": [], "playlists": [], "shows": [], "saved_entities": [], "settings": {}
        }
        """#.utf8))
        let collection = SyncCollection(sync)
        let rows = collection.items(for: "all-tracks").items
        let preview = try XCTUnwrap(rows.first { $0.id == "song" })
        XCTAssertEqual(try payload(XCTUnwrap(preview.trackShareURL(in: nil)))["yt"] as? String, "dQw4w9WgXcQ")
        XCTAssertEqual(try payload(XCTUnwrap(preview.trackShareURL(in: collection, heldTrackID: "copy")))["yt"] as? String, "9bZkp7q19f0")
        XCTAssertNil(preview.trackShareURL(in: collection, heldTrackID: "local"))
        XCTAssertNil(preview.trackShareURL(in: collection, heldTrackID: "missing"))
        for ref in ["file:local", "item:unavailable", "item:episode", "episode:opaque", "catalog_track:unresolved"] {
            let item = try XCTUnwrap(Card(
                ref: ref, title: "Track", playable: Playable(ref: ref, media: MediaAccess.prefix + ref), actions: [.play]
            ).playbackItem)
            XCTAssertNil(item.trackShareURL(in: collection), ref)
        }
    }

    func testCapsuleRejectsInvalidIdentityAndOversizePayload() {
        let oversized = String(repeating: "日", count: 256)
        XCTAssertNil(TrackSharePolicy.capsule(
            video: "dQw4w9WgXcQ", rawTitle: oversized, rawArtist: oversized, rawAlbum: oversized, duration: nil
        )?.url)
        XCTAssertNil(TrackSharePolicy.capsule(
            video: "https://station/secret", rawTitle: "Song", rawArtist: nil, rawAlbum: nil, duration: nil
        ))
    }

    func testParseRoundTripsGeneratedURLAndLegacySharedFragment() throws {
        let capsule = try XCTUnwrap(TrackSharePolicy.capsule(
            video: "dQw4w9WgXcQ", rawTitle: "Never Gonna", rawArtist: "Rick", rawAlbum: "Single", duration: 212
        ))
        let parsedDirect = try XCTUnwrap(TrackSharePolicy.parse(try XCTUnwrap(capsule.url)))
        XCTAssertEqual(parsedDirect, capsule)

        let fragment = try XCTUnwrap(capsule.url?.fragment)
        let token = String(fragment.dropFirst(2))
        let legacyURL = try XCTUnwrap(URL(string: "https://station.example/player/#/?shared=\(token)"))
        XCTAssertEqual(TrackSharePolicy.parse(legacyURL), capsule)

        let appSchemeURL = try XCTUnwrap(URL(string: "soundsible://open?t=\(token)"))
        XCTAssertEqual(TrackSharePolicy.parse(appSchemeURL), capsule)
    }

    private func payload(_ url: URL) throws -> [String: Any] {
        let fragment = try XCTUnwrap(url.fragment)
        XCTAssertTrue(fragment.hasPrefix("t="))
        let encoded = fragment.dropFirst(2)
        XCTAssertNotNil(encoded.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression))
        let base64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let data = try XCTUnwrap(Data(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4)))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
