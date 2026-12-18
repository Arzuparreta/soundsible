import Foundation
import SoundsibleContract
import XCTest
@testable import SoundsibleCore

final class RemoteControlTests: XCTestCase {
    private let remoteRoot: URL = (0..<5)
        .reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        .appendingPathComponent("shared/remote")

    func testEveryCommandInSharedRegistryParsesAndIOSExcludesVolumeCommands() throws {
        struct CommandsRegistry: Decodable {
            let `protocol`: Int
            let commands: [String: [String: String]]
        }
        let data = try Data(contentsOf: remoteRoot.appendingPathComponent("commands.json"))
        let registry = try JSONDecoder().decode(CommandsRegistry.self, from: data)

        XCTAssertEqual(registry.protocol, 1)
        XCTAssertEqual(Set(RemoteCommand.allNames), Set(registry.commands.keys))
        XCTAssertFalse(RemoteCommand.supportedIOSNames.contains("transport.set_volume"))
        XCTAssertFalse(RemoteCommand.supportedIOSNames.contains("transport.set_muted"))
        XCTAssertEqual(RemoteCommand.supportedIOSNames.count, registry.commands.count - 2)

        let sampleTrack: JSONValue = .object([
            "id": .string("trk-1"),
            "title": .string("Track One"),
            "artist": .string("Artist"),
        ])

        let validSamples: [DeviceCommand] = [
            DeviceCommand(name: "transport.play"),
            DeviceCommand(name: "transport.pause"),
            DeviceCommand(name: "transport.next"),
            DeviceCommand(name: "transport.previous"),
            DeviceCommand(name: "transport.seek", args: ["position_sec": .number(42.5)]),
            DeviceCommand(name: "transport.set_shuffle", args: ["on": .bool(true)]),
            DeviceCommand(name: "transport.set_repeat", args: ["mode": .string("all")]),
            DeviceCommand(name: "transport.set_volume", args: ["level": .number(0.75)]),
            DeviceCommand(name: "transport.set_muted", args: ["on": .bool(false)]),
            DeviceCommand(name: "play.tracks", args: ["tracks": .array([sampleTrack]), "index": .number(0)]),
            DeviceCommand(name: "queue.add", args: ["track": sampleTrack, "at": .string("next")]),
            DeviceCommand(name: "queue.move", args: ["queue_id": .string("q1"), "before_queue_id": .string("q2")]),
            DeviceCommand(name: "queue.remove", args: ["queue_id": .string("q1")]),
            DeviceCommand(name: "queue.play_entry", args: ["queue_id": .string("q1")]),
            DeviceCommand(name: "radio.start", args: ["track": sampleTrack]),
            DeviceCommand(name: "radio.stop"),
            DeviceCommand(name: "dj.start", args: ["tracks": .array([sampleTrack]), "label": .string("Late Set")]),
            DeviceCommand(name: "dj.start_from_current"),
            DeviceCommand(name: "dj.stop"),
            DeviceCommand(name: "dj.place", args: ["tracks": .array([sampleTrack]), "before_queue_id": .null]),
            DeviceCommand(name: "dj.promote", args: ["queue_id": .string("q1")]),
            DeviceCommand(name: "dj.avoid", args: ["queue_id": .string("q1")]),
            DeviceCommand(name: "dj.add_source", args: ["tracks": .array([sampleTrack]), "label": .string("Ambient")]),
            DeviceCommand(name: "dj.remove_source", args: ["source_id": .string("src-1")]),
            DeviceCommand(name: "dj.change_session", args: ["tracks": .array([sampleTrack]), "label": .string("House")]),
            DeviceCommand(name: "dj.repair"),
            DeviceCommand(name: "dj.set_mixing", args: ["on": .bool(false)]),
            DeviceCommand(name: "session.export"),
            DeviceCommand(name: "session.import", args: ["state": .object(["track": sampleTrack])]),
            DeviceCommand(name: "session.release"),
        ]
        XCTAssertEqual(Set(validSamples.map(\.name)), Set(registry.commands.keys))
        for sample in validSamples {
            XCTAssertNotNil(RemoteCommand(sample), "Failed to parse valid command \(sample.name)")
        }

        XCTAssertNil(RemoteCommand(DeviceCommand(name: "transport.play", args: ["extra": .bool(true)])))
        XCTAssertNil(RemoteCommand(DeviceCommand(name: "transport.set_volume", args: ["level": .number(1.5)])))
        XCTAssertNil(RemoteCommand(DeviceCommand(name: "play.tracks", args: ["tracks": .array([sampleTrack]), "index": .number(2)])))
        XCTAssertNil(RemoteCommand(DeviceCommand(name: "queue.add", args: ["track": sampleTrack, "at": .string("middle")])))
        XCTAssertNil(RemoteCommand(DeviceCommand(name: "unknown.cmd")))
    }

    func testPlayQueueMoveUpcomingRespectsLanesAndRoundTripsSession() throws {
        func song(_ id: String, trackID: String) -> PlayableItem {
            PlayableItem(
                id: id,
                kind: "track",
                trackID: trackID,
                itemID: id,
                title: "Title \(id)",
                artist: "Artist",
                album: "Album",
                durationSec: 200,
                streamURL: "/api/v1/media/file:\(trackID)",
                isPlayable: true
            )
        }

        var queue = PlayQueue(items: [song("c1", trackID: "f1"), song("c2", trackID: "f2"), song("c3", trackID: "f3")], startIndex: 0)
        queue.addRequests([song("m1", trackID: "fm1"), song("m2", trackID: "fm2")])
        queue.repeatMode = .all

        let manual = queue.upcoming.filter { $0.lane == .manual }
        let context = queue.upcoming.filter { $0.lane == .context }
        XCTAssertEqual(manual.count, 2)
        XCTAssertEqual(context.count, 2)

        // Crossing lane boundaries is refused; reordering inside the same lane succeeds.
        XCTAssertFalse(queue.moveUpcoming(manual[0].id, before: context[0].id))
        XCTAssertTrue(queue.moveUpcoming(manual[1].id, before: manual[0].id))
        XCTAssertEqual(queue.upcoming.prefix(2).map(\.item.id), ["m2", "m1"])

        let exported = try XCTUnwrap(queue.exportSession(positionSec: 42.5, isPlaying: true))
        let imported = try XCTUnwrap(PlayQueue.importSession(exported, collection: nil))
        XCTAssertEqual(imported.positionSec, 42.5, accuracy: 1e-6)
        XCTAssertTrue(imported.isPlaying)
        XCTAssertEqual(imported.queue.repeatMode, .all)
        XCTAssertEqual(imported.queue.current?.id, "c1")
        XCTAssertEqual(imported.queue.upcoming.map(\.item.id), ["m2", "m1", "c2", "c3"])
        XCTAssertNotNil(imported.queue.occurrence(byQueueID: imported.queue.upcoming[0].queueID))
    }

    func testRemoteControlStoreHandlesClockOffsetRevGuardsAndResumeBanner() {
        var store = RemoteControlStore()
        store.selectRemote("speaker")

        let track = PlaybackTrack(id: "t1", title: "Song", artist: "Artist", album: "Album", duration: 240, source: "local")
        let playingDevice = Device(
            deviceId: "speaker",
            deviceName: "Living Room",
            deviceType: .desktop,
            formFactor: .computer,
            online: true,
            socketActive: true,
            protocol: 1,
            commands: ["transport.play", "transport.pause"],
            playing: DevicePlaying(track: track, isPlaying: true, positionSec: 30, measuredAtMs: 1_000_000, mode: .normal, rev: 10)
        )
        store.applyDeviceList([playingDevice], serverNowMs: 1_005_000, localNowMs: 1_000_000)
        // Server clock is +5000ms ahead of local clock.
        XCTAssertEqual(store.serverClockOffsetMs, 5000, accuracy: 1e-6)

        store.markPendingCommandRev(12, now: 1_000.0)
        let stale = DeviceState(
            deviceId: "speaker",
            rev: 11,
            trackId: "t1",
            track: track,
            positionSec: 31,
            isPlaying: true,
            measuredAtMs: 1_002_000,
            live: ["duration": .number(240)],
            session: ["v": .number(1)],
            serverNowMs: 1_005_000
        )
        XCTAssertFalse(store.applyDeviceState(stale, localNowMs: 1_000_500))

        let fresh = DeviceState(
            deviceId: "speaker",
            rev: 12,
            trackId: "t1",
            track: track,
            positionSec: 35,
            isPlaying: true,
            measuredAtMs: 1_005_000,
            live: ["duration": .number(240)],
            session: ["v": .number(1)],
            serverNowMs: 1_005_000
        )
        XCTAssertTrue(store.applyDeviceState(fresh, localNowMs: 1_000_000))
        XCTAssertNil(store.pendingRev)

        // At localNowMs = 1_004_000 (+5000ms offset = 1_009_000ms server time), 4s elapsed -> 39s.
        XCTAssertEqual(store.interpolatedPositionSec(localNowMs: 1_004_000), 39.0, accuracy: 1e-6)

        // Delta publication without session preserves previous session.
        let delta = DeviceState(
            deviceId: "speaker",
            rev: 13,
            trackId: "t1",
            track: track,
            positionSec: 40,
            isPlaying: true,
            measuredAtMs: 1_010_000,
            live: ["duration": .number(240)],
            session: nil,
            serverNowMs: 1_010_000
        )
        XCTAssertTrue(store.applyDeviceState(delta, localNowMs: 1_005_000))
        XCTAssertNotNil(store.watchedState?.session)

        // Resume banner appears only when targeting local with no local playback.
        store.selectLocal()
        let candidate = store.resumeCandidate(ownDeviceID: "iphone", localHasPlayback: false)
        XCTAssertEqual(candidate?.deviceID, "speaker")
        if let candidate {
            store.dismissResumeBanner(for: candidate)
            XCTAssertNil(store.resumeCandidate(ownDeviceID: "iphone", localHasPlayback: false))
        }
    }

    func testWireTrackPreviewPrefersIdAndPendingCatalogDoesNotFabricateCatalogTrack() {
        let preview = PlayableItem.fromWireTrack([
            "id": .string("dQw4w9WgXcQ"),
            "source": .string("preview"),
            "youtube_id": .string("staleSeed99"),
            "title": .string("Preview Cut"),
            "artist": .string("Artist"),
        ])
        XCTAssertNotNil(preview)
        XCTAssertEqual(preview?.listeningEvidence?.youtubeID, "dQw4w9WgXcQ")
        XCTAssertNil(preview?.streamURL)
        XCTAssertEqual(preview?.isPlayable, true)

        let pending = PlayableItem.fromWireTrack([
            "id": .string("pending-1"),
            "source": .string("preview"),
            "title": .string("Pending Cut"),
            "artist": .string("Artist"),
            "pendingResolve": .object(["catalogItemId": .string("12345678")]),
        ])
        XCTAssertNotNil(pending)
        XCTAssertNil(pending?.streamURL)
        XCTAssertEqual(pending?.listeningEvidence?.deezerID, "12345678")
        XCTAssertEqual(pending?.isPlayable, true)
    }

    func testExportAndImportSessionRoundTripsAutoModeAndDjWorkspace() throws {
        let track = PlayableItem(
            id: "f1",
            kind: "track",
            trackID: "f1",
            title: "Opening Cut",
            artist: "DJ",
            streamURL: "/api/v1/media/file:f1",
            isPlayable: true
        )
        var dj = DjSessionState()
        dj.isActive = true
        _ = dj.addSource(label: "Warmup", tracks: [track])
        dj.recordHeard(track)

        let queue = PlayQueue(items: [track], startIndex: 0)
        let exported = try XCTUnwrap(queue.exportSession(
            positionSec: 12.5,
            isPlaying: true,
            mode: "auto",
            radioSeed: nil,
            autoWorkspace: dj.exportWorkspace()
        ))

        let imported = try XCTUnwrap(PlayQueue.importSession(exported, collection: nil))
        XCTAssertEqual(imported.mode, "auto")
        XCTAssertNotNil(imported.autoWorkspace)

        var restored = DjSessionState()
        restored.restoreWorkspace(imported.autoWorkspace, collection: nil)
        XCTAssertEqual(restored.sources.count, 1)
        XCTAssertEqual(restored.sources.first?.label, "Warmup")
        XCTAssertEqual(restored.sources.first?.tracks.first?.title, "Opening Cut")
    }
}
