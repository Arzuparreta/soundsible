import Foundation
import SoundsibleContract
import XCTest
@testable import SoundsibleCore

final class DjEngineTests: XCTestCase {
    private let contractsRoot: URL = (0..<5)
        .reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        .appendingPathComponent("shared/contracts")

    func testSharedDjRouteRules() throws {
        let data = try Data(contentsOf: contractsRoot.appendingPathComponent("dj_route_rules.json"))
        let doc = try JSONDecoder().decode(RouteRulesDocument.self, from: data)
        XCTAssertFalse(doc.cases.isEmpty)

        for entry in doc.cases {
            let rows = (entry.rows ?? []).map(\.policyRow)
            let future = (entry.future ?? []).map(\.policyRow)
            switch entry.rule {
            case "editable_from":
                let actual = DjRoutePolicy.editableFrom(rows: rows, current: entry.current!, floor: entry.floor!)
                XCTAssertEqual(actual, entry.expectInt, entry.name)
            case "block":
                let actual = DjRoutePolicy.block(rows: rows, target: entry.target!)
                XCTAssertEqual(actual, entry.expectStrings, entry.name)
            case "move":
                let actual = DjRoutePolicy.moveBefore(
                    rows: rows, target: entry.target!, before: entry.before, floor: entry.floor!
                )
                XCTAssertEqual(actual, entry.expectStrings, entry.name)
            case "request_insertion":
                let actual = DjRoutePolicy.requestInsertion(rows: rows, floor: entry.floor!, before: entry.before)
                XCTAssertEqual(actual, entry.expectInt, entry.name)
            case "remove":
                let actual = DjRoutePolicy.removed(rows: rows, target: entry.target!)
                XCTAssertEqual(actual, entry.expectStrings ?? [], entry.name)
            case "repair_horizon":
                let actual = DjRoutePolicy.repairHorizon(future: future, limit: entry.limit!)
                XCTAssertEqual(actual, entry.expectInt, entry.name)
            case "session_survivors":
                let actual = DjRoutePolicy.sessionSurvivors(future: future, lead: entry.lead)
                XCTAssertEqual(actual, entry.expectStrings ?? [], entry.name)
            case "replan":
                let previous = (entry.previous ?? []).map(\.policyRow)
                let generated = (entry.generated ?? []).map(\.policyRow)
                let actual = DjRoutePolicy.replan(previous: previous, generated: generated)
                if entry.hasExpectAndroidNull {
                    XCTAssertNil(actual, entry.name)
                } else {
                    XCTAssertEqual(actual, entry.expectStrings, entry.name)
                }
            default:
                XCTFail("Unknown rule \(entry.rule) in \(entry.name)")
            }
        }
    }

    func testSharedServerPlanContracts() throws {
        let decoder = JSONDecoder()
        for filename in ["dj_structural_plans.json", "dj_echo_plans.json", "dj_metric_plans.json"] {
            let data = try Data(contentsOf: contractsRoot.appendingPathComponent(filename))
            let vectors = try decoder.decode([PlanVector].self, from: data)
            XCTAssertFalse(vectors.isEmpty, filename)

            for vector in vectors {
                let transition = vector.transition
                let proposal = DjTransitionProposal(fromKey: "current", transition: transition)
                let plan = try XCTUnwrap(
                    DjPlanPolicy.resolve(
                        fromKey: "current",
                        durationSec: vector.duration,
                        proposal: proposal,
                        mixing: true
                    ),
                    "\(filename): \(vector.name)"
                )
                let expectedOutRate = transition.outPlaybackRate ?? 1.0
                XCTAssertEqual(plan.outRate, expectedOutRate, accuracy: 1e-6, vector.name)
                if let ramp = transition.outRateRamp {
                    XCTAssertEqual(plan.rampStartSec, plan.outCueSec - ramp.leadSeconds, accuracy: 1e-6, vector.name)
                    XCTAssertEqual(plan.rampEndSec, plan.rampStartSec + ramp.seconds, accuracy: 1e-6, vector.name)
                    XCTAssertEqual(plan.inSpeed, transition.playbackRate * expectedOutRate, accuracy: 1e-6, vector.name)
                }

                let expectedTechnique: DjTechnique = if let raw = vector.resolved?.technique {
                    DjTechnique(DjTransitionPlan.Technique(rawValue: raw))
                } else {
                    DjTechnique(transition.technique)
                }
                let expectedOutCue = vector.resolved?.outCue ?? transition.outCue ?? 0
                XCTAssertEqual(plan.technique, expectedTechnique, "\(filename): \(vector.name)")
                XCTAssertEqual(plan.outCueSec, expectedOutCue, accuracy: 1e-6, "\(filename): \(vector.name)")
                XCTAssertEqual(plan.inCueSec, transition.inCue, accuracy: 1e-6, "\(filename): \(vector.name)")
                XCTAssertEqual(plan.overlapSec, transition.overlapSeconds, accuracy: 1e-6, "\(filename): \(vector.name)")
                XCTAssertEqual(plan.rate, transition.playbackRate, accuracy: 1e-6, "\(filename): \(vector.name)")
                if let expectedEcho = transition.echoDelaySeconds {
                    XCTAssertEqual(plan.echoDelaySec ?? -1, expectedEcho, accuracy: 1e-6, vector.name)
                } else {
                    XCTAssertNil(plan.echoDelaySec, vector.name)
                }
            }
        }
    }

    func testIncompleteMetricPlanDowngradesAndSplitRatesCheckBounds() throws {
        let data = try Data(contentsOf: contractsRoot.appendingPathComponent("dj_metric_plans.json"))
        let vectors = try JSONDecoder().decode([PlanVector].self, from: data)
        let first = try XCTUnwrap(vectors.first)
        var brokenSync = try XCTUnwrap(first.transition.sync)
        brokenSync.inBarSeconds = 2.0
        var brokenTransition = first.transition
        brokenTransition.sync = brokenSync
        let downgraded = try XCTUnwrap(
            DjPlanPolicy.resolve(
                fromKey: "current",
                durationSec: 240,
                proposal: DjTransitionProposal(fromKey: "current", transition: brokenTransition),
                mixing: true
            )
        )
        XCTAssertEqual(downgraded.technique, .structuralFade)
        XCTAssertEqual(downgraded.rate, 1.0, accuracy: 1e-6)

        for splitVector in vectors where splitVector.split == true {
            var badRate = splitVector.transition
            badRate.outPlaybackRate = 1.09
            XCTAssertNil(DjPlanPolicy.deckRates(for: badRate))
            let resolved = try XCTUnwrap(
                DjPlanPolicy.resolve(
                    fromKey: "current",
                    durationSec: 240,
                    proposal: DjTransitionProposal(fromKey: "current", transition: badRate),
                    mixing: true
                )
            )
            XCTAssertEqual(resolved.technique, .structuralFade)
        }
    }

    func testDirectTransitionIgnoresMixAndEffectsLimiterStayFinite() {
        let direct = DjPlanPolicy.resolve(fromKey: "a", durationSec: 200, proposal: nil, mixing: false)
        XCTAssertEqual(direct?.technique, .direct)
        XCTAssertEqual(direct?.overlapSec, 0)

        let swap = DjMixCurve.sample(progress: 0.5, technique: DjTechnique.bassSwap)
        XCTAssertLessThan(swap.outLowDb, 0)
        XCTAssertLessThan(swap.inLowDb, 0)
        let directPt = DjMixCurve.sample(progress: 0.5, technique: .direct)
        XCTAssertEqual(directPt.outGain, 1.0)
        XCTAssertEqual(directPt.inGain, 0.0)

        let rateReturn = DjRateReturn(startRate: 1.04, startMediaSec: 10.0)
        XCTAssertEqual(rateReturn.rate(atMediaSec: 10.0), 1.04, accuracy: 1e-6)
        XCTAssertEqual(rateReturn.rate(atMediaSec: 14.0), 1.02, accuracy: 1e-4)
        XCTAssertTrue(rateReturn.isFinished(atMediaSec: 18.0))
        XCTAssertEqual(rateReturn.rate(atMediaSec: 18.0), 1.0, accuracy: 1e-6)

        let fx = DjDeckEffects(sampleRate: 48_000, channels: 2)
        fx.setLowShelf(db: -12)
        fx.setLowpass(frequencyHz: 1_200)
        fx.setEchoDelay(seconds: 0.5)
        fx.echoWet = 0.24
        fx.level = 1.5
        let limiter = DjMixLimiter(sampleRate: 48_000)
        limiter.setMixActive(true)

        var buffer = (0..<1024).map { Float(sin(Double($0) * 0.1)) * 1.4 }
        buffer[10] = .nan
        buffer.withUnsafeMutableBufferPointer { ptr in
            fx.process(interleaved: ptr.baseAddress!, frameCount: 512, channels: 2)
            limiter.process(interleaved: ptr.baseAddress!, frameCount: 512, channels: 2)
        }
        XCTAssertTrue(buffer.allSatisfy { $0.isFinite && abs($0) <= 1.0 })
    }

    func testSessionStateSourcesAndHeardCap() {
        var session = DjSessionState()
        let t1 = PlayableItem(id: "t1", kind: "track", trackID: "f1", title: "One", isPlayable: true)
        let s1 = session.addSource(label: "Warmup", tracks: [t1])
        XCTAssertEqual(s1.activation, 1)
        for i in 0..<20 {
            session.recordHeard(PlayableItem(id: "h\(i)", kind: "track", trackID: "fh\(i)", title: "H\(i)", isPlayable: true))
        }
        XCTAssertEqual(session.heard.count, 15)
        XCTAssertEqual(session.exportWorkspace()["sources"] != nil, true)
    }

    func testDjPlanAdaptersRoundTripSourceAndRoute() throws {
        let item = PlayableItem(
            id: "item:1",
            kind: "track",
            trackID: "file_42",
            itemID: "item_42",
            title: "Night Drive",
            artist: "Kavinsky",
            album: "OutRun",
            durationSec: 215,
            artworkURL: "/api/artwork/file_42",
            streamURL: "/api/media/file:file_42",
            loudnessLufs: -11.4,
            loudnessPeakDbtp: -0.6,
            listeningEvidence: ListeningEvidence(youtubeID: "dQw4w9WgXcQ"),
            isPlayable: true
        )
        let sourceTrack = item.djSourceTrack
        XCTAssertEqual(sourceTrack.id, "file_42")
        XCTAssertEqual(sourceTrack.trackId, "file_42")
        XCTAssertEqual(sourceTrack.youtubeId, "dQw4w9WgXcQ")
        XCTAssertEqual(sourceTrack.source, "local")

        let entry = DjRouteEntry(queueID: "q-1", item: item, kind: .bridge, ownerQueueID: "q-0")
        let wire = entry.routeOccurrenceInput
        XCTAssertEqual(wire.queueId, "q-1")
        XCTAssertEqual(wire.routeKind, "bridge")
        XCTAssertEqual(wire.id, "file_42")

        let payload = """
        {
          "item_id": "item_99",
          "id": "yt:abc",
          "youtube_id": "abc",
          "title": "Catalog Cut",
          "artist": "Justice",
          "album": "Cross",
          "duration": 198,
          "source": "preview",
          "source_pool": "discovery",
          "recommendation_identity": "rec:1",
          "recommendation_source": "auto_mode",
          "loudness_lufs": -12.0,
          "loudness_peak_dbtp": -1.0,
          "transition": {
            "technique": "long_blend",
            "in_cue": 0,
            "overlap_seconds": 6,
            "playback_rate": 1.0,
            "score": 0.9,
            "confidence": 0.8,
            "fallback": false
          },
          "analysis": { "duration": 198, "bpm": 122.0, "confidence": 0.9, "analysed": true },
          "playable": {
            "ref": "catalog_track:99",
            "media": "/api/media/catalog_track:99",
            "collection_keys": ["yt:abc"],
            "duration": 198,
            "item_id": "item_99"
          }
        }
        """
        let routeItem = try JSONDecoder().decode(DjRouteItem.self, from: Data(payload.utf8))
        let playable = routeItem.playbackItem(collection: nil)
        XCTAssertNotNil(playable)
        XCTAssertEqual(playable?.title, "Catalog Cut")
        XCTAssertEqual(playable?.loudnessLufs, -12.0)
        XCTAssertEqual(playable?.loudnessPeakDbtp, -1.0)
        XCTAssertEqual(playable?.listeningEvidence?.youtubeID, "abc")

        let openingPayload = """
        {
          "item_id": "item_open",
          "id": "yt:open",
          "youtube_id": "open",
          "title": "Opening Cut",
          "artist": "Justice",
          "album": "Cross",
          "duration": 210,
          "source": "preview",
          "source_pool": "discovery",
          "recommendation_identity": "rec:open",
          "recommendation_source": "auto_mode",
          "loudness_lufs": -11.5,
          "loudness_peak_dbtp": -0.8,
          "playable": {
            "ref": "catalog_track:100",
            "media": "/api/media/catalog_track:100",
            "collection_keys": ["yt:open"],
            "duration": 210,
            "item_id": "item_open"
          }
        }
        """
        let openingItem = try JSONDecoder().decode(ListeningPlanItem.self, from: Data(openingPayload.utf8))
        XCTAssertNotNil(openingItem.playbackItem)
        let adaptedOpening = openingItem.playbackItem(collection: nil)
        XCTAssertNotNil(adaptedOpening)
        XCTAssertEqual(adaptedOpening?.title, "Opening Cut")
        XCTAssertEqual(adaptedOpening?.loudnessLufs, -11.5)
        XCTAssertEqual(adaptedOpening?.loudnessPeakDbtp, -0.8)
        XCTAssertEqual(adaptedOpening?.listeningEvidence?.youtubeID, "open")

        let manualPlan = DjResolvedPlan(
            technique: .longBlend,
            outCueSec: 0,
            inCueSec: 0,
            overlapSec: 6.0,
            rate: 1.0,
            phaseToleranceSec: 0.005,
            echoDelaySec: nil,
            outRate: 1.0,
            rampStartSec: 0,
            rampEndSec: 0
        )
        XCTAssertEqual(manualPlan.overlapSec, 6.0)
        XCTAssertEqual(manualPlan.inSpeed, 1.0)
    }

    func testCatalogAndPreviewSourceTrackMappingAndMultiKeyYoutubeEvidence() throws {
        let multiKeyPlayable = Playable(
            ref: "catalog_track:multi",
            media: "/api/v1/media/catalog_track:multi",
            collectionKeys: ["yt:dQw4w9WgXcQ", "deezer:12345"],
            duration: 213
        )
        let card = Card(
            ref: multiKeyPlayable.ref,
            title: "Never Gonna",
            subtitle: "Rick Astley",
            playable: multiKeyPlayable,
            actions: [.play],
            catalog: CatalogCardDetails(artist: "Rick Astley", album: "Whenever")
        )
        let previewItem = try XCTUnwrap(card.playbackItem)
        XCTAssertEqual(previewItem.listeningEvidence?.youtubeID, "dQw4w9WgXcQ")
        let previewWire = previewItem.djSourceTrack
        XCTAssertEqual(previewWire.source, "preview")
        XCTAssertEqual(previewWire.id, "dQw4w9WgXcQ")
        XCTAssertEqual(previewWire.youtubeId, "dQw4w9WgXcQ")
        XCTAssertNil(previewWire.trackId)

        let unresolvedCatalog = PlayableItem(
            id: "catalog_track:no-yt",
            kind: "playable",
            trackID: nil,
            itemID: "item-55",
            title: "Unresolved Cut",
            artist: "Artist",
            isPlayable: true
        )
        let catalogWire = unresolvedCatalog.djSourceTrack
        XCTAssertEqual(catalogWire.source, "catalog")
        XCTAssertEqual(catalogWire.id, "item-55")
        XCTAssertNil(catalogWire.trackId)
        XCTAssertNil(catalogWire.youtubeId)
    }

    func testDjBackupRouteSelectPrioritizesArtistThenFavouritesAndSkipsPodcasts() {
        let seed = PlayableItem(id: "seed", kind: "track", trackID: "t-seed", title: "Seed", artist: "Daft Punk", isPlayable: true)
        let sameArtist = PlayableItem(id: "same", kind: "track", trackID: "t-same", title: "One More Time", artist: "daft punk", isPlayable: true)
        let fav = PlayableItem(id: "fav", kind: "track", trackID: "t-fav", title: "Genesis", artist: "Justice", isPlayable: true)
        let other = PlayableItem(id: "other", kind: "track", trackID: "t-other", title: "Kelly Watch the Stars", artist: "Air", isPlayable: true)
        let podcast = PlayableItem(id: "pod", kind: "podcast_episode", trackID: "t-pod", title: "Ep 1", artist: "Host", isPlayable: true)
        let unavailable = PlayableItem(id: "dead", kind: "track", trackID: "t-dead", title: "Missing", artist: "Daft Punk", isPlayable: false)

        let backup = DjBackupRoute.select(
            seed: seed,
            collectionTracks: [seed, podcast, unavailable, other, fav, sameArtist],
            favourites: [fav],
            excluding: [],
            limit: 4
        )
        XCTAssertEqual(backup.map(\.id), ["same", "fav", "other"])
    }
}

private struct RouteRulesDocument: Decodable {
    let cases: [RouteRuleCase]
}

private struct RouteRuleRowInput: Decodable {
    let key: String
    let kind: String
    let owner: String?
    let group: String?
    let recording: String?

    var policyRow: DjRouteRow {
        DjRouteRow(key: key, kind: kind, owner: owner, group: group, recording: recording)
    }
}

private struct RouteRuleCase: Decodable {
    let rule: String
    let name: String
    let rows: [RouteRuleRowInput]?
    let future: [RouteRuleRowInput]?
    let previous: [RouteRuleRowInput]?
    let generated: [RouteRuleRowInput]?
    let current: Int?
    let floor: Int?
    let limit: Int?
    let target: String?
    let before: String?
    let lead: String?
    let expectInt: Int?
    let expectStrings: [String]?
    let hasExpectAndroidNull: Bool

    enum CodingKeys: String, CodingKey {
        case rule, name, rows, future, previous, generated, current, floor, limit, target, before, lead, expect
        case expectAndroid = "expect_android"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rule = try c.decode(String.self, forKey: .rule)
        name = try c.decode(String.self, forKey: .name)
        rows = try c.decodeIfPresent([RouteRuleRowInput].self, forKey: .rows)
        future = try c.decodeIfPresent([RouteRuleRowInput].self, forKey: .future)
        previous = try c.decodeIfPresent([RouteRuleRowInput].self, forKey: .previous)
        generated = try c.decodeIfPresent([RouteRuleRowInput].self, forKey: .generated)
        current = try c.decodeIfPresent(Int.self, forKey: .current)
        floor = try c.decodeIfPresent(Int.self, forKey: .floor)
        limit = try c.decodeIfPresent(Int.self, forKey: .limit)
        target = try c.decodeIfPresent(String.self, forKey: .target)
        before = try c.decodeIfPresent(String.self, forKey: .before)
        lead = try c.decodeIfPresent(String.self, forKey: .lead)
        hasExpectAndroidNull = try c.contains(.expectAndroid) && c.decodeNil(forKey: .expectAndroid)
        if let intVal = try? c.decode(Int.self, forKey: .expect) {
            expectInt = intVal
            expectStrings = nil
        } else if let strVals = try? c.decode([String].self, forKey: .expect) {
            expectInt = nil
            expectStrings = strVals
        } else {
            expectInt = nil
            expectStrings = nil
        }
    }
}

private struct PlanVector: Decodable {
    struct ResolvedOverride: Decodable {
        let technique: String?
        let outCue: Double?
        enum CodingKeys: String, CodingKey {
            case technique
            case outCue = "out_cue"
        }
    }

    let name: String
    let duration: Double
    let split: Bool?
    let transition: DjTransitionPlan
    let resolved: ResolvedOverride?
}
