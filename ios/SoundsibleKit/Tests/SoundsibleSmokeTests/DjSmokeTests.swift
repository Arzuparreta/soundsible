import XCTest
import SoundsibleContract
@testable import SoundsibleCore

/// plan -> place -> repair -> transition against the real engine, under the
/// work owner the engine expects. A wrong owner header answers
/// `400 {"error":"invalid work owner"}`.
final class DjSmokeTests: XCTestCase {
    func testDjRouteEndToEndUnderTheEngineWorkOwner() async throws {
        let engine = try SmokeEngine.connect()
        let client = engine.client
        let station = engine.station

        let fetched = try await client.syncCollection(cursor: nil, using: station)
        let sync = try XCTUnwrap(fetched)
        let songs = sync.files.filter { !$0.id.isEmpty && !$0.title.isEmpty }
        guard songs.count >= 6 else { throw XCTSkip("The library needs at least six songs.") }
        func input(_ song: CollectionSong) -> DjSourceTrackInput {
            DjSourceTrackInput(
                id: song.id, trackId: song.id, itemId: song.itemId, title: song.title,
                artist: song.artist, album: song.album, duration: song.duration, source: "local"
            )
        }
        let seeds = Array(songs.prefix(4)).map(input)

        let work = client.djWork
        work.beginSession()
        do {
            // plan
            let plan = try await work.plan(
                sources: [DjSourceInput(id: "smoke-source", label: "smoke", activation: 1, tracks: seeds)],
                limit: 6,
                using: station
            )
            XCTAssertFalse(plan.planId.isEmpty)
            XCTAssertFalse(plan.items.isEmpty, "the plan returned no items (warming: \(String(describing: plan.warming)))")

            func occurrence(_ item: DjRouteItem, index: Int) -> DjRouteOccurrenceInput {
                DjRouteOccurrenceInput(
                    id: item.trackId ?? item.itemId ?? item.id, trackId: item.trackId, youtubeId: item.youtubeId,
                    itemId: item.itemId, title: item.title, artist: item.artist, album: item.album,
                    duration: item.duration, source: item.trackId != nil ? "local" : "catalog",
                    queueId: item.requestId ?? "q\(index)", routeKind: item.routeKind?.rawValue ?? "generated"
                )
            }
            let route = plan.items.enumerated().map { occurrence($0.element, index: $0.offset) }
            let seed = seeds[0]

            // dj-work under the same owner
            try await work.syncWork(tracks: Array(seeds.prefix(3)), revision: 1, using: station)

            // place
            let extra = input(songs[5])
            let placement = try await work.place(
                seed: seed, route: route, track: extra, requestedQueueId: "smoke-request", using: station
            )
            XCTAssertEqual(placement.requestedQueueId, "smoke-request")

            // repair
            let repair = try await work.repair(seed: seed, route: route, exclude: [], limit: 4, using: station)
            XCTAssertGreaterThan(repair.v, 0)

            // transition
            let transition = try await work.transition(from: seeds[0], to: seeds[1], using: station)
            XCTAssertNotNil(transition.analysis)
        } catch {
            await work.endSession(using: station)
            throw error
        }
        await work.endSession(using: station)
    }
}
