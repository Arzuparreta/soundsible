import XCTest
import SoundsibleContract
@testable import SoundsibleCore

/// Calls that change state, restricted to what the test made itself or can put back.
final class MutationSmokeTests: XCTestCase {
    func testPlaylistLifecycleOnAPlaylistTheTestCreates() async throws {
        let engine = try SmokeEngine.connect()
        let client = engine.client
        let station = engine.station
        let fetched = try await client.syncCollection(cursor: nil, using: station)
        let before = try XCTUnwrap(fetched)
        guard let song = before.files.first(where: { $0.ref != nil }), let songRef = song.ref else {
            throw XCTSkip("The library has no song to put in a playlist.")
        }

        let name = "ios-rework smoke \(Int(Date().timeIntervalSince1970))"
        let created = try await client.sendCommand(.createPlaylist, CommandRequest(ref: "station:collection", name: name), using: station)
        let playlist = try XCTUnwrap(created.item ?? created.ref as Ref?)
        var members: [String] = []
        do {
            let added = try await client.sendCommand(
                .addToPlaylist, CommandRequest(ref: songRef, playlist: playlist), using: station
            )
            XCTAssertTrue(added.status == .done || added.status == .unchanged)

            let afterAdd = try await client.syncCollection(cursor: nil, using: station)
            let mine = try XCTUnwrap(afterAdd?.playlists.first { $0.ref == playlist })
            XCTAssertEqual(mine.name, name)
            members = try mine.itemIds ?? mine.items.map { ref in
                let found = afterAdd?.items.first { $0.ref == ref } ?? afterAdd?.files.first { $0.ref == ref }
                return try XCTUnwrap(found).itemId ?? found!.id
            }
            XCTAssertEqual(members.count, 1)

            let renamed = name + " renamed"
            let updated = try await client.sendCommand(
                .updatePlaylist,
                CommandRequest(ref: playlist, name: renamed, expectedTrackIds: members),
                using: station
            )
            XCTAssertTrue(updated.status == .done || updated.status == .unchanged)

            let copy = try await client.sendCommand(
                .duplicatePlaylist,
                CommandRequest(ref: playlist, copySuffix: "copy", numberedCopySuffix: "copy {n}"),
                using: station
            )
            if let copyRef = copy.item {
                _ = try await client.sendCommand(
                    .deletePlaylist, CommandRequest(ref: copyRef, expectedTrackIds: members), using: station
                )
            }
        } catch {
            _ = try? await client.sendCommand(
                .deletePlaylist, CommandRequest(ref: playlist, expectedTrackIds: members), using: station
            )
            throw error
        }
        _ = try await client.sendCommand(
            .deletePlaylist, CommandRequest(ref: playlist, expectedTrackIds: members), using: station
        )
        let after = try await client.syncCollection(cursor: nil, using: station)
        XCTAssertEqual(after?.playlists.map(\.ref).sorted(), before.playlists.map(\.ref).sorted())
    }

    func testFavouriteToggleIsPutBack() async throws {
        let engine = try SmokeEngine.connect()
        let client = engine.client
        let station = engine.station
        let fetched = try await client.syncCollection(cursor: nil, using: station)
        let sync = try XCTUnwrap(fetched)
        guard let saved = sync.saved.first(where: { !$0.favourite }),
              let ref = sync.items.first(where: { $0.itemId == saved.itemId })?.ref else {
            throw XCTSkip("Needs a saved, not favourited song so the toggle can be put back exactly.")
        }
        _ = try await client.sendCommand(.favourite, CommandRequest(ref: ref), using: station)
        _ = try await client.sendCommand(.unfavourite, CommandRequest(ref: ref), using: station)
        let after = try await client.syncCollection(cursor: nil, using: station)
        XCTAssertEqual(after?.saved.first { $0.itemId == saved.itemId }?.favourite, false)
    }

    func testSettingsAreWrittenWithTheValuesTheyAlreadyHave() async throws {
        let engine = try SmokeEngine.connect()
        let client = engine.client
        let station = engine.station
        let settings = try await client.playbackSettings(using: station)
        try await client.setVolumeLeveling(settings.volumeLeveling, using: station)
        try await client.setDjMixing(settings.djMixing, using: station)
        try await client.setAutoplayDefault(settings.autoplayEnabled, using: station)
        let country = try await client.podcastCountrySettings(using: station)
        try await client.setPodcastCountry(country.country, using: station)
        let prefs = try await client.downloaderPreferences(using: station)
        let echoed = try await client.updateDownloaderPreferences(
            DownloaderPreferencesUpdate(
                quality: prefs.quality, autoUpdateYtdlp: prefs.autoUpdateYtdlp, autoUpdateCurlCffi: prefs.autoUpdateCurlCffi
            ),
            using: station
        )
        XCTAssertEqual(echoed, prefs)
        let after = try await client.playbackSettings(using: station)
        XCTAssertEqual(after, settings)
    }
}
