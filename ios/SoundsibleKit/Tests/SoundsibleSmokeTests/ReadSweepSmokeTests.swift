import XCTest
import SoundsibleContract
@testable import SoundsibleCore

/// Every read the client makes, against a live engine.
final class ReadSweepSmokeTests: XCTestCase {
    func testEveryReadIsAcceptedByTheEngine() async throws {
        let engine = try SmokeEngine.connect()
        let client = engine.client
        let station = engine.station
        let ledger = SmokeLedger()

        await ledger.record("stationSession") { _ = try await client.stationSession() }
        await ledger.record("mediaAccess") { _ = try await client.mediaAccess() }
        await ledger.record("homePage") { _ = try await client.homePage() }
        await ledger.record("discoverPage") { _ = try await client.discoverPage(using: station) }
        await ledger.record("newReleasesPage") { _ = try await client.newReleasesPage(using: station) }
        await ledger.record("syncCollection") { _ = try await client.syncCollection(cursor: nil, using: station) }
        await ledger.record("recentPlayback") { _ = try await client.recentPlayback(using: station) }
        await ledger.record("searchPage music") { _ = try await client.searchPage("love") }
        await ledger.record("searchPage youtube") { _ = try await client.searchPage("love", mode: .youtube) }
        await ledger.record("podcastsPage query") { _ = try await client.podcastsPage(query: "history", using: station) }
        await ledger.record("podcastsPage") { _ = try await client.podcastsPage(using: station) }
        await ledger.record("pairedDevices") { _ = try await client.pairedDevices(using: station) }
        await ledger.record("podcastCountrySettings") { _ = try await client.podcastCountrySettings(using: station) }
        await ledger.record("stationDownloadQueue") { _ = try await client.stationDownloadQueue(using: station) }
        await ledger.record("downloaderPreferences") { _ = try await client.downloaderPreferences(using: station) }
        await ledger.record("autoplayDefault") { _ = try await client.autoplayDefault(using: station) }
        await ledger.record("discoverySettings") { _ = try await client.discoverySettings(using: station) }
        await ledger.record("playbackSettings") { _ = try await client.playbackSettings(using: station) }
        await ledger.record("stationUpdates") { _ = try await client.stationUpdates(using: station) }
        await ledger.record("stationComponents") { _ = try await client.stationComponents(using: station) }
        await ledger.record("latestRelease") { _ = try await client.latestRelease() }
        await ledger.record("loudnessStatus") { _ = try await client.loudnessStatus(using: station) }
        await ledger.record("libraryScanStatus") { _ = try await client.libraryScanStatus(using: station) }
        await ledger.record("subsonicStatus") { _ = try await client.subsonicStatus(using: station) }
        await ledger.record("scrobbleStatus") { _ = try await client.scrobbleStatus(using: station) }
        await ledger.record("migrationJobs") { _ = try await client.migrationJobs(using: station) }
        await ledger.record("playbackDevices") { _ = try await client.playbackDevices(using: station) }
        await ledger.record("playbackDevicesSnapshot") { _ = try await client.playbackDevicesSnapshot(using: station) }
        await ledger.record("pairingSessions") { _ = try await client.pairingSessions(using: station) }
        await ledger.record("stationUsers") { _ = try await client.stationUsers(using: station) }
        await ledger.record("stationInvites") { _ = try await client.stationInvites(using: station) }
        await ledger.record("verifyPairing (sign-in token is not a paired device)") {
            do { _ = try await client.verifyPairing(); XCTFail("expected 403 for a sign-in token") }
            catch SoundsibleError.forbidden {}
        }

        // Calls that need something to point at, taken from the library itself.
        let sync = try await client.syncCollection(cursor: nil, using: station)
        let song = sync?.files.first(where: { $0.ref != nil }) ?? sync?.items.first(where: { $0.ref != nil })
        if let ref = song?.ref {
            await ledger.record("lyrics") { _ = try await client.lyrics(ref: ref, using: station) }
        }
        // Entity pages: follow cards and groups the engine itself offers.
        let search = try await client.searchPage("love")
        let home = try await client.homePage()
        let cards = (search.sections + home.sections).flatMap(\.cards)
        for prefix in ["catalog_album", "catalog_artist", "show"] {
            if let card = cards.first(where: { $0.ref.hasPrefix(prefix + ":") }) {
                await ledger.record("page(ref: \(prefix))") { _ = try await client.page(ref: card.ref) }
            }
        }
        if let album = sync?.albums?.first {
            await ledger.record("page(ref: local album)") { _ = try await client.page(ref: album.ref) }
        }
        if let artist = sync?.artists?.first {
            await ledger.record("page(ref: local artist)") { _ = try await client.page(ref: artist.ref) }
        }

        ledger.assertAllPassed()
    }
}
