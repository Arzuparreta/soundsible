import XCTest
import SoundsibleContract
@testable import SoundsibleCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Answers canned responses and records what was asked.
final class StubTransport: HTTPTransport, @unchecked Sendable {
    struct Exchange {
        let status: Int
        let body: Data
    }

    private let lock = NSLock()
    private var queued: [Exchange]
    private let onSend: @Sendable () throws -> Void
    private(set) var requests: [URLRequest] = []

    init(_ queued: [Exchange], onSend: @escaping @Sendable () throws -> Void = {}) {
        self.queued = queued
        self.onSend = onSend
    }

    convenience init(status: Int = 200, json: String) {
        self.init([Exchange(status: status, body: Data(json.utf8))])
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        // `withLock` rather than `lock()`/`unlock()`: Swift 6 rejects the pair
        // in an async context, because nothing stops a suspension between them
        // from parking the task while it still holds the lock.
        let exchange = lock.withLock {
            requests.append(request)
            return queued.isEmpty ? Exchange(status: 500, body: Data()) : queued.removeFirst()
        }

        try onSend()
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: exchange.status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (exchange.body, response)
    }
}

private func makeStore(
    base: String = "http://soundsible.local:5005",
    token: String = "tok"
) -> InMemoryTokenStore {
    InMemoryTokenStore(
        connection: ServerConnection(baseURL: URL(string: base)!, token: token)
    )
}

final class SoundsibleClientTests: XCTestCase {
    func testVisibleCodeClaimRequestsAppPermissionsWithoutChangingThePairingResponse() async throws {
        let transport = StubTransport(status: 201, json: #"{"token":"paired-token","auto_confirmed":true}"#)
        let client = SoundsibleClient(transport: transport, tokenStore: InMemoryTokenStore())
        let claim = try await client.claimPairingCode(
            baseURL: URL(string: "http://soundsible.local:5005")!,
            code: "abcd2345",
            deviceName: "iPhone"
        )

        XCTAssertEqual(claim.token, "paired-token")
        let request = try XCTUnwrap(transport.requests.first)
        let data = try XCTUnwrap(request.httpBody)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(request.url?.path, "/api/pairing/sessions/claim")
        XCTAssertEqual(payload["code"] as? String, "ABCD2345")
        XCTAssertEqual(payload["device_type"] as? String, "ios")
        XCTAssertEqual(payload["app_access"] as? Bool, true)
    }

    func testTrackMetadataWritesUseExactRefAndPairedAuthorization() async throws {
        let response = Data(#"{"status":"success","ref":"file:~encoded"}"#.utf8)
        let transport = StubTransport(Array(repeating: .init(status: 200, body: response), count: 3))
        let store = makeStore()
        let client = SoundsibleClient(transport: transport, tokenStore: store)
        let station = try XCTUnwrap(store.load())
        let ref = "file:~encoded"

        try await client.editTrackMetadata("New", artist: "Artist", album: "Album", albumArtist: nil, ref: ref, using: station)
        try await client.uploadTrackArtwork(Data([1, 2, 3]), ref: ref, using: station)
        try await client.removeTrackArtwork(ref: ref, using: station)

        let requests = transport.requests
        XCTAssertEqual(requests.map { $0.url?.path }, ["metadata", "cover", "cover/none"].map { "/api/v1/library/files/\(ref)/\($0)" })
        XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "POST" && $0.value(forHTTPHeaderField: "Authorization") == "Bearer tok" })
        let json = try JSONSerialization.jsonObject(with: XCTUnwrap(requests[0].httpBody)) as? [String: Any]
        XCTAssertEqual(json?["title"] as? String, "New")
        XCTAssertTrue(json?["album_artist"] is NSNull)
        XCTAssertTrue(requests[1].value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
        XCTAssertNotNil(requests[1].httpBody?.range(of: Data([1, 2, 3])))
        XCTAssertNil(requests[2].httpBody)
    }

    func testAutoplayReadsThePairedAccountDefaultWithoutWritingIt() async throws {
        let transport = StubTransport(json: #"{"autoplay_enabled":false}"#)
        let store = makeStore()
        let client = SoundsibleClient(transport: transport, tokenStore: store)
        let enabled = try await client.autoplayDefault(using: XCTUnwrap(store.load()))

        XCTAssertFalse(enabled)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/discovery/settings")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertNil(request.httpBody)
    }

    func testAutoplayDefaultWritesBooleanThroughThePairedCommandChannel() async throws {
        let transport = StubTransport(json: """
        {"verb":"set_autoplay_default","ref":"station:playback","status":"done"}
        """)
        let store = makeStore()
        let client = SoundsibleClient(transport: transport, tokenStore: store)

        try await client.setAutoplayDefault(false, using: XCTUnwrap(store.load()))

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/v1/commands/set_autoplay_default")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Soundsible-Contract"), "1")
        XCTAssertNotNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
        let body = try JSONDecoder().decode(CommandRequest.self, from: XCTUnwrap(request.httpBody))
        XCTAssertEqual(body, CommandRequest(ref: "station:playback", enabled: false))
    }

    func testAutoplayDefaultDoesNotWriteToAnOldPairing() async throws {
        let transport = StubTransport(json: "{}")
        let store = makeStore()
        let previous = try XCTUnwrap(makeStore(token: "previous").load())
        let client = SoundsibleClient(transport: transport, tokenStore: store)

        do {
            try await client.setAutoplayDefault(true, using: previous)
            XCTFail("The old pairing should have been rejected")
        } catch is CancellationError {
            XCTAssertTrue(transport.requests.isEmpty)
        }
    }

    func testAutoplayDefaultRejectsAReadFromAReplacedPairing() async throws {
        let store = makeStore()
        let previous = try XCTUnwrap(store.load())
        let replacement = try XCTUnwrap(makeStore(token: "replacement").load())
        let transport = StubTransport([
            .init(status: 200, body: Data(#"{"autoplay_enabled":false}"#.utf8)),
        ], onSend: { try store.save(replacement) })
        let client = SoundsibleClient(transport: transport, tokenStore: store)

        do {
            _ = try await client.autoplayDefault(using: previous)
            XCTFail("The response belongs to the old pairing")
        } catch is CancellationError {
            XCTAssertEqual(transport.requests.count, 1)
        }
    }

    func testAutoplayDefaultRequiresACompletedCommand() async throws {
        let transport = StubTransport(json: """
        {"verb":"set_autoplay_default","ref":"station:playback","status":"queued"}
        """)
        let store = makeStore()
        let client = SoundsibleClient(transport: transport, tokenStore: store)

        do {
            try await client.setAutoplayDefault(true, using: XCTUnwrap(store.load()))
            XCTFail("A pending command should fail the save")
        } catch SoundsibleError.transport {
            XCTAssertEqual(transport.requests.count, 1)
        }
    }

    func testPairedDevicesReadAndRevokeUseThePairedAccount() async throws {
        let responses: [(Int, String)] = [
            (200, #"{"devices":[{"ref":"paired_device:phone","name":"Phone","device_type":"ios","last_used_at":null,"is_current":true}]}"#),
            (200, #"{"verb":"revoke_paired_device","ref":"paired_device:phone","status":"done"}"#),
            (404, #"{"error":"Paired device not found","code":"paired_device_not_found"}"#),
        ]
        let transport = StubTransport(responses.map { .init(status: $0.0, body: Data($0.1.utf8)) })
        let store = makeStore()
        let station = try XCTUnwrap(store.load())
        let client = SoundsibleClient(transport: transport, tokenStore: store)

        let devices = try await client.pairedDevices(using: station)
        let device = try XCTUnwrap(devices.first)
        XCTAssertEqual(device.name, "Phone")
        XCTAssertTrue(device.isCurrent)
        XCTAssertNil(device.lastUsedAt)
        let confirmed = try await client.revokePairedDevice(device.ref, using: station)
        XCTAssertTrue(confirmed)
        let stale = try await client.revokePairedDevice("paired_device:stale", using: station)
        XCTAssertFalse(stale)

        let requests = transport.requests
        XCTAssertEqual(requests.map { $0.url?.path }, [
            "/api/v1/session/paired-devices",
            "/api/v1/commands/revoke_paired_device",
            "/api/v1/commands/revoke_paired_device",
        ])
        XCTAssertEqual(requests.map { $0.httpMethod }, ["GET", "POST", "POST"])
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer tok" })
        XCTAssertNotNil(requests[1].value(forHTTPHeaderField: "Idempotency-Key"))
        let write = try JSONDecoder().decode(CommandRequest.self, from: XCTUnwrap(requests[1].httpBody))
        XCTAssertEqual(write, CommandRequest(ref: "paired_device:phone"))
    }

    func testPairedDevicesRejectAnOldPairingBeforeMakingRequests() async throws {
        let transport = StubTransport(json: #"{"devices":[]}"#)
        let store = makeStore()
        let station = try XCTUnwrap(store.load())
        try store.clear()
        let client = SoundsibleClient(transport: transport, tokenStore: store)
        do {
            _ = try await client.pairedDevices(using: station)
            XCTFail("An old pairing should not read paired devices")
        } catch is CancellationError {
            XCTAssertTrue(transport.requests.isEmpty)
        }
    }

    func testPodcastCountryUsesThePairedAccountAndVersionedCommand() async throws {
        let responses = [
            #"{"country":"us","countries":["es","us"]}"#,
            #"{"verb":"set_podcast_country","ref":"station:podcasts","status":"done"}"#,
        ]
        let transport = StubTransport(responses.map { .init(status: 200, body: Data($0.utf8)) })
        let store = makeStore()
        let station = try XCTUnwrap(store.load())
        let client = SoundsibleClient(transport: transport, tokenStore: store)
        let settings = try await client.podcastCountrySettings(using: station)
        XCTAssertEqual(settings.country, "us")
        XCTAssertEqual(settings.countries, ["es", "us"])
        try await client.setPodcastCountry("es", using: station)

        let requests = transport.requests
        XCTAssertEqual(requests.map { $0.url?.path }, ["/api/v1/session/podcast-country", "/api/v1/commands/set_podcast_country"])
        XCTAssertEqual(requests.map { $0.httpMethod }, ["GET", "POST"])
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer tok" })
        let write = try JSONDecoder().decode(CommandRequest.self, from: XCTUnwrap(requests[1].httpBody))
        XCTAssertEqual(write, CommandRequest(ref: "station:podcasts", country: "es"))
    }

    func testDiscoveryLearningReadsAndWritesThePairedAccount() async throws {
        let responses = [
            #"{"learning_enabled":true}"#,
            #"{"verb":"set_discovery_learning","ref":"station:discover","status":"done"}"#,
            #"{"verb":"reset_discovery_profile","ref":"station:discover","status":"done"}"#,
        ]
        let transport = StubTransport(responses.map { .init(status: 200, body: Data($0.utf8)) })
        let store = makeStore()
        let station = try XCTUnwrap(store.load())
        let client = SoundsibleClient(transport: transport, tokenStore: store)
        let resetKey = UUID()

        let settings = try await client.discoverySettings(using: station)
        XCTAssertTrue(settings.learningEnabled)
        try await client.updateDiscoveryLearning(false, idempotencyKey: UUID(), using: station)
        try await client.updateDiscoveryLearning(nil, idempotencyKey: resetKey, using: station)

        let requests = transport.requests
        XCTAssertEqual(requests.map { $0.url?.path }, [
            "/api/v1/session/discovery-settings",
            "/api/v1/commands/set_discovery_learning",
            "/api/v1/commands/reset_discovery_profile",
        ])
        XCTAssertEqual(requests.map { $0.httpMethod }, ["GET", "POST", "POST"])
        for request in requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Soundsible-Contract"), "1")
        }
        let toggle = try JSONDecoder().decode(CommandRequest.self, from: XCTUnwrap(requests[1].httpBody))
        XCTAssertEqual(toggle, CommandRequest(ref: "station:discover", enabled: false))
        let reset = try JSONDecoder().decode(CommandRequest.self, from: XCTUnwrap(requests[2].httpBody))
        XCTAssertEqual(reset, CommandRequest(ref: "station:discover"))
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "Idempotency-Key"), resetKey.uuidString)
    }

    func testListeningEventUsesCapturedPairingAndExpectedAccount() async throws {
        let transport = StubTransport(json: #"{"recorded":false}"#)
        let store = makeStore()
        let current = try XCTUnwrap(store.load())
        let client = SoundsibleClient(transport: transport, tokenStore: store)
        let report = ListeningEventRequest(
            accountId: "account-ana", event: .musicPlayed30s,
            payload: ListeningEventPayload(
                mediaType: .musicTrack, trackId: "file-1", title: "Song", artist: "Artist",
                source: "library", playSessionId: "occurrence", listenedSec: 30, durationSec: 180
            )
        )
        let old = ServerConnection(baseURL: current.baseURL, token: "former-token")
        do {
            _ = try await client.recordListeningEvent(report, using: old)
            XCTFail("An old pairing should not submit listening to the current account")
        } catch is CancellationError {
            XCTAssertTrue(transport.requests.isEmpty)
        }

        let receipt = try await client.recordListeningEvent(report, using: current)
        XCTAssertFalse(receipt.recorded)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.url?.path, "/api/v1/session/listening-events")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Soundsible-Contract"), "1")
        XCTAssertEqual(
            try JSONDecoder().decode(ListeningEventRequest.self, from: XCTUnwrap(request.httpBody)), report
        )
    }

    func testDiscoveryLearningRejectsAnUnconfirmedReset() async throws {
        let transport = StubTransport(json: #"{"verb":"reset_discovery_profile","ref":"station:discover","status":"queued"}"#)
        let store = makeStore()
        let client = SoundsibleClient(transport: transport, tokenStore: store)

        do {
            try await client.updateDiscoveryLearning(nil, idempotencyKey: UUID(), using: XCTUnwrap(store.load()))
            XCTFail("An unfinished reset should fail the save")
        } catch SoundsibleError.transport {
            XCTAssertEqual(transport.requests.count, 1)
        }
    }

    func testStationDownloadQueueUsesPairedConnectionAndTypedActions() async throws {
        let transport = StubTransport(json: """
        {"jobs":[{"ref":"download_job:opaque","title":"Episode","status":"interrupted",
                  "progress_percent":12.5,"actions":["retry_download_job","cancel_download_job"]}]}
        """)
        let store = makeStore()
        let station = try XCTUnwrap(store.load())
        let client = SoundsibleClient(transport: transport, tokenStore: store)

        let queue = try await client.stationDownloadQueue(using: station)
        let job = try XCTUnwrap(queue.jobs.first)
        XCTAssertEqual(job.ref, "download_job:opaque")
        XCTAssertEqual(job.status, .interrupted)
        XCTAssertEqual(job.progressPercent, 12.5)
        XCTAssertEqual(job.actions, [.retryDownloadJob, .cancelDownloadJob])
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/v1/downloads/queue")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Soundsible-Contract"), "1")
    }

    func testDownloaderPreferencesReadAndWriteUseThePairedStation() async throws {
        let initial = #"{"quality":"normal","auto_update_ytdlp":true,"auto_update_curl_cffi":false}"#
        let confirmed = #"{"quality":"normal","auto_update_ytdlp":true,"auto_update_curl_cffi":true}"#
        let transport = StubTransport([
            .init(status: 200, body: Data(initial.utf8)),
            .init(status: 200, body: Data(confirmed.utf8)),
        ])
        let store = makeStore()
        let station = try XCTUnwrap(store.load())
        let client = SoundsibleClient(transport: transport, tokenStore: store)

        let read = try await client.downloaderPreferences(using: station)
        XCTAssertEqual(read, DownloaderPreferences(
            quality: .normal, autoUpdateYtdlp: true, autoUpdateCurlCffi: false
        ))
        let saved = try await client.updateDownloaderPreferences(
            DownloaderPreferencesUpdate(autoUpdateCurlCffi: true), using: station
        )
        XCTAssertEqual(saved, DownloaderPreferences(
            quality: .normal, autoUpdateYtdlp: true, autoUpdateCurlCffi: true
        ))
        XCTAssertEqual(transport.requests.map(\.httpMethod), ["GET", "POST"])
        for request in transport.requests {
            XCTAssertEqual(request.url?.path, "/api/v1/downloads/preferences")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Soundsible-Contract"), "1")
        }
        let body = try XCTUnwrap(transport.requests.last?.httpBody)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Bool])
        XCTAssertEqual(fields, ["auto_update_curl_cffi": true])
    }

    func testDownloaderPreferencesDiscardAWriteResponseAfterRePairing() async throws {
        let store = makeStore()
        let station = try XCTUnwrap(store.load())
        let replacement = try XCTUnwrap(makeStore(token: "replacement").load())
        let transport = StubTransport([
            .init(status: 200, body: Data(
                #"{"quality":"low","auto_update_ytdlp":false,"auto_update_curl_cffi":false}"#.utf8
            )),
        ], onSend: { try store.save(replacement) })
        let client = SoundsibleClient(transport: transport, tokenStore: store)

        do {
            _ = try await client.updateDownloaderPreferences(DownloaderPreferencesUpdate(quality: .low), using: station)
            XCTFail("The replacement pairing must not receive the old station's settings")
        } catch is CancellationError {
            XCTAssertEqual(transport.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        }
    }

    func testDiscoveryReadsUseIndependentRoutesAndOptInToRefresh() async throws {
        let transport = StubTransport([
            .init(status: 200, body: Data("""
            {"kind":"discover","partial":false,"generated_at":1,"revalidating":true,
             "notice":{"catalogue":"main","key":"searchHome.preparing","params":{}},
             "sections":[{"id":"songs","layout":"rows","cards":[
               {"ref":"catalog_track:recording","title":"Song","actions":["play","not_interested","less_from_artist"],
                "playable":{"ref":"catalog_track:recording","media":"/api/v1/media/catalog_track:recording"},
                "feedback_ref":"discovery_feedback:recording","feedback_artist_ref":"discovery_artist:artist"}
             ]}]}
            """.utf8)),
            .init(status: 200, body: Data("""
            {"kind":"new_releases","partial":false,"generated_at":1,"sections":[]}
            """.utf8)),
        ])
        let client = SoundsibleClient(transport: transport, tokenStore: makeStore())

        let discover = try await client.discoverPage(refresh: true)
        let releases = try await client.newReleasesPage()

        XCTAssertEqual(discover.kind, .discover)
        XCTAssertEqual(discover.revalidating, true)
        XCTAssertEqual(discover.notice?.key, "searchHome.preparing")
        let card = try XCTUnwrap(discover.sections.first?.cards.first)
        XCTAssertEqual(card.feedbackRef, "discovery_feedback:recording")
        XCTAssertEqual(card.feedbackArtistRef, "discovery_artist:artist")
        XCTAssertTrue(card.actions.contains(.lessFromArtist))
        XCTAssertEqual(card.playbackItem?.streamURL, "/api/v1/media/catalog_track:recording")
        XCTAssertEqual(card.playbackItem?.radioRef, "catalog_track:recording")
        XCTAssertEqual(releases.kind, .newReleases)
        XCTAssertNil(releases.revalidating)
        XCTAssertEqual(transport.requests.map(\.httpMethod), ["GET", "GET"])
        XCTAssertEqual(transport.requests[0].url?.path, "/api/v1/pages/discover")
        XCTAssertEqual(transport.requests[0].url?.query, "refresh=1")
        XCTAssertEqual(transport.requests[1].url?.path, "/api/v1/pages/new_releases")
        XCTAssertNil(transport.requests[1].url?.query)
    }

    func testDiscoveryFeedbackCommandsSendOpaqueReferences() async throws {
        let transport = StubTransport([
            .init(status: 200, body: Data("""
            {"verb":"not_interested","ref":"discovery_feedback:recording","status":"done","undo_ref":"undo:event"}
            """.utf8)),
            .init(status: 200, body: Data("""
            {"verb":"undo_discovery_feedback","ref":"undo:event","status":"done"}
            """.utf8)),
        ])
        let client = SoundsibleClient(transport: transport, tokenStore: makeStore())
        let key = UUID()

        let feedback = try await client.sendCommand(
            .notInterested, CommandRequest(ref: "discovery_feedback:recording"), idempotencyKey: key
        )
        let undoRef = try XCTUnwrap(feedback.undoRef)
        let undo = try await client.sendCommand(.undoDiscoveryFeedback, CommandRequest(ref: undoRef))

        XCTAssertEqual(undo.status, .done)
        XCTAssertEqual(transport.requests[0].url?.path, "/api/v1/commands/not_interested")
        XCTAssertEqual(transport.requests[0].value(forHTTPHeaderField: "Idempotency-Key"), key.uuidString)
        XCTAssertEqual(transport.requests[1].url?.path, "/api/v1/commands/undo_discovery_feedback")
        let body = try XCTUnwrap(transport.requests[1].httpBody)
        XCTAssertEqual(try JSONDecoder().decode(CommandRequest.self, from: body).ref, "undo:event")
    }

    func testHandshakeDeclaresTheContractAndIntersectsCapabilities() async throws {
        let transport = StubTransport(json: """
        {"engine_version":"test","contract":{"current":1,"served":[0,1],"client":1,"verdict":"ok"},
         "requires_login":true,"account":null,"products":[],"capabilities":["search","podcasts","future"]}
        """)
        let client = SoundsibleClient(transport: transport, tokenStore: makeStore())

        let session = try await client.stationSession()

        XCTAssertEqual(session.capabilities(implemented: [.search, .radio]), [.search])
        XCTAssertEqual(transport.requests[0].url?.path, "/api/session")
        XCTAssertEqual(transport.requests[0].value(forHTTPHeaderField: "X-Soundsible-Contract"), "1")
    }

    func testHandshakeRecognizesAnAppOutsideTheCompatibilityWindow() async throws {
        let transport = StubTransport(json: """
        {"engine_version":"test","contract":{"current":3,"served":[2,3],"client":1,"verdict":"update_app"},
         "requires_login":true,"account":null,"products":[],"capabilities":[]}
        """)
        let client = SoundsibleClient(transport: transport, tokenStore: makeStore())

        let session = try await client.stationSession()

        XCTAssertEqual(session, .updateApp)
    }

    func testMissingHandshakeRequiresAnEngineUpdate() async throws {
        let client = SoundsibleClient(
            transport: StubTransport(status: 404, json: "{}"),
            tokenStore: makeStore()
        )

        let session = try await client.stationSession()

        XCTAssertEqual(session, .updateEngine)
    }

    // MARK: - Failures

    func testUnauthorizedIsDistinctFromOtherFailures() async {
        let transport = StubTransport(status: 401, json: #"{"error":"Authentication required"}"#)
        let client = SoundsibleClient(transport: transport, tokenStore: makeStore())

        do {
            _ = try await client.homePage()
            XCTFail("A 401 must not look like success")
        } catch {
            XCTAssertEqual(error as? SoundsibleError, .unauthorized)
        }
    }

    func testServerErrorMessageIsSurfaced() async {
        let transport = StubTransport(status: 404, json: #"{"error":"Playlist not found"}"#)
        let client = SoundsibleClient(transport: transport, tokenStore: makeStore())

        do {
            _ = try await client.page(ref: "playlist:missing")
            XCTFail("A 404 must not look like success")
        } catch {
            XCTAssertEqual(
                error as? SoundsibleError,
                .http(status: 404, message: "Playlist not found")
            )
        }
    }

    func testWithoutAPairedServerNothingIsSent() async {
        let transport = StubTransport(json: "{}")
        let client = SoundsibleClient(transport: transport, tokenStore: InMemoryTokenStore())

        do {
            _ = try await client.homePage()
            XCTFail("An unpaired app must not reach the network")
        } catch {
            XCTAssertEqual(error as? SoundsibleError, .notConfigured)
            XCTAssertTrue(transport.requests.isEmpty)
        }
    }

    // MARK: - Writes

    func testExplicitCommandContextRejectsAnOldPairing() async throws {
        let transport = StubTransport(json: #"{"verb":"save","ref":"item:song","status":"done"}"#)
        let store = makeStore()
        let current = try XCTUnwrap(store.load())
        let old = ServerConnection(baseURL: current.baseURL, token: "former-token")
        let client = SoundsibleClient(transport: transport, tokenStore: store)
        let request = CommandRequest(ref: "item:song")

        do {
            _ = try await client.sendCommand(.save, request, using: old)
            XCTFail("Expected stale pairing to be rejected")
        } catch is CancellationError {
            XCTAssertTrue(transport.requests.isEmpty)
        }

        let result = try await client.sendCommand(.save, request, using: current)
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(transport.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
    }

    func testDeviceRegistrationAnnouncesItselfAsIOS() async throws {
        let transport = StubTransport(json: "{}")
        let client = SoundsibleClient(transport: transport, tokenStore: makeStore())

        try await client.registerDevice(
            DeviceRegistration(deviceID: "abc", deviceName: "iPhone")
        )

        let request = transport.requests[0]
        XCTAssertEqual(request.httpMethod, "POST")
        let body = try XCTUnwrap(request.httpBody)
        let decoded = try JSONDecoder().decode(DeviceRegistration.self, from: body)
        XCTAssertEqual(decoded.deviceType, "ios")
        XCTAssertEqual(decoded.deviceID, "abc")
    }

    func testPlaybackStateIsPublishedAsAPut() async throws {
        let transport = StubTransport(json: "{}")
        let client = SoundsibleClient(transport: transport, tokenStore: makeStore())

        try await client.publishPlaybackState(
            RemotePlaybackState(trackID: "t1", positionSec: 12.5, isPlaying: true, deviceID: "abc")
        )

        let request = transport.requests[0]
        XCTAssertEqual(request.httpMethod, "PUT")
        XCTAssertEqual(request.url?.path, "/api/playback/state")
        let json = try JSONSerialization.jsonObject(
            with: try XCTUnwrap(request.httpBody)
        ) as? [String: Any]
        XCTAssertEqual(json?["track_id"] as? String, "t1")
        XCTAssertEqual(json?["position_sec"] as? Double, 12.5)
    }
}

final class ServerConnectionTests: XCTestCase {
    func testRelativePathsResolveAgainstTheServerRoot() {
        let connection = ServerConnection(
            baseURL: URL(string: "http://100.64.0.1:5005")!,
            token: "t"
        )

        XCTAssertEqual(
            connection.resolve("/api/static/stream/t1")?.absoluteString,
            "http://100.64.0.1:5005/api/static/stream/t1"
        )
    }

    func testAbsoluteURLsArePassedThrough() {
        let connection = ServerConnection(
            baseURL: URL(string: "http://100.64.0.1:5005")!,
            token: "t"
        )

        XCTAssertEqual(
            connection.resolve("https://cdn.example.com/cover.jpg")?.absoluteString,
            "https://cdn.example.com/cover.jpg"
        )
    }

    func testBaseURLWithASubPathIsPreserved() {
        let connection = ServerConnection(
            baseURL: URL(string: "https://home.example.ts.net/soundsible/")!,
            token: "t"
        )

        XCTAssertEqual(
            connection.resolve("api/car/home")?.absoluteString,
            "https://home.example.ts.net/soundsible/api/car/home"
        )
    }
}

final class SoundsibleClientChannelsTests: XCTestCase {
    private func makeClient(
        status: Int = 200,
        json: String = "{}"
    ) -> (SoundsibleClient, StubTransport, ServerConnection) {
        let station = ServerConnection(baseURL: URL(string: "https://station.example:5005")!, token: "tok")
        let transport = StubTransport(status: status, json: json)
        let client = SoundsibleClient(transport: transport, tokenStore: InMemoryTokenStore(connection: station))
        return (client, transport, station)
    }

    func testSessionLoginAndInviteAcceptUsePublicRoutes() async throws {
        let authJSON = #"""
        {
          "token": "new-tok",
          "token_id": "tok-1",
          "requires_login": true,
          "user": {
            "id": "u1",
            "username": "ana",
            "display_name": "Ana",
            "role": "member",
            "has_password": true
          }
        }
        """#
        let transport = StubTransport([
            .init(status: 200, body: Data(authJSON.utf8)),
            .init(status: 201, body: Data(authJSON.utf8)),
            .init(status: 200, body: Data(#"{"valid":true}"#.utf8)),
        ])
        let client = SoundsibleClient(transport: transport, tokenStore: InMemoryTokenStore())
        let baseURL = URL(string: "https://station.example:5005")!

        let signedIn = try await client.login(
            baseURL: baseURL, username: "ana", password: "secret", deviceName: "iPhone"
        )
        XCTAssertEqual(signedIn.token, "new-tok")
        XCTAssertEqual(transport.requests[0].url?.path, "/api/v1/session/login")
        XCTAssertNil(transport.requests[0].value(forHTTPHeaderField: "Authorization"))

        let invited = try await client.acceptInvite(
            baseURL: baseURL, token: "inv-tok", username: "ana", password: "secret", deviceName: "iPhone"
        )
        XCTAssertEqual(invited.user.username, "ana")
        XCTAssertEqual(transport.requests[1].url?.path, "/api/v1/session/invite-accept")

        let preview = try await client.previewInvite(baseURL: baseURL, token: "inv-tok")
        XCTAssertTrue(preview.valid)
        XCTAssertEqual(transport.requests[2].url?.path, "/api/invites/inv-tok/preview")
    }

    func testTvAuthSendsCSRFHeaderAndSessionPlaybackSettingsDecode() async throws {
        let (client, transport, station) = makeClient()
        let tvTransport = StubTransport([
            .init(status: 200, body: Data(#"{"code":"ABCD-1234","device_name":"Living Room TV","status":"pending","expires_at":"2026-12-31T00:00:00Z"}"#.utf8)),
            .init(status: 200, body: Data(#"{"autoplay_enabled":true,"volume_leveling":false,"dj_mixing":true}"#.utf8)),
            .init(status: 200, body: Data(#"{"services":[],"custom_servers":true}"#.utf8)),
            .init(status: 200, body: Data(#"{"devices":[],"server_now_ms":1000}"#.utf8)),
            .init(status: 200, body: Data(#"{"status":"applied","rev":9}"#.utf8)),
        ])
        let tvClient = SoundsibleClient(transport: tvTransport, tokenStore: InMemoryTokenStore(connection: station))
        _ = (client, transport)

        let tv = try await tvClient.tvAuthLookup(code: "ABCD-1234", using: station)
        XCTAssertEqual(tv.deviceName, "Living Room TV")
        XCTAssertEqual(tvTransport.requests[0].value(forHTTPHeaderField: "X-Soundsible-CSRF"), "1")

        let settings = try await tvClient.playbackSettings(using: station)
        XCTAssertFalse(settings.volumeLeveling)
        XCTAssertTrue(settings.djMixing)

        let scrobble = try await tvClient.scrobbleStatus(using: station)
        XCTAssertTrue(scrobble.customServers)

        let snapshot = try await tvClient.playbackDevicesSnapshot(using: station)
        XCTAssertEqual(snapshot.serverNowMs, 1000)

        let transfer = try await tvClient.transferPlayback(from: "dev-a", to: "dev-b", using: station)
        XCTAssertEqual(transfer.status, .applied)
        XCTAssertEqual(transfer.rev, 9)
        XCTAssertEqual(tvTransport.requests[4].url?.path, "/api/devices/transfer")
    }

    func testDjAndMigrationAndLyricsRefreshSendExpectedPaths() async throws {
        let lyricsJSON = #"""
        {"status":"ready","lines":[],"plain":null,"instrumental":false,"credit":null,"timing_safe":false,"synced_duration":null,"offset_ms":null,"timing_editable":false}
        """#
        let migrationJSON = #"""
        {"jobs":[]}
        """#
        let songJSON = DjSourceTrackInput(id: "s1", trackId: "f1", title: "One", artist: "A")
        let transport = StubTransport([
            .init(status: 200, body: Data(lyricsJSON.utf8)),
            .init(status: 200, body: Data(#"{"status":"started","dry_run":true,"limit":0}"#.utf8)),
            .init(status: 200, body: Data(migrationJSON.utf8)),
            .init(status: 200, body: Data(#"{"active":false}"#.utf8)),
        ])
        let station = ServerConnection(baseURL: URL(string: "https://station.example:5005")!, token: "tok")
        let client = SoundsibleClient(transport: transport, tokenStore: InMemoryTokenStore(connection: station))

        _ = try await client.lyrics(ref: "file:f1", refresh: true, using: station)
        XCTAssertEqual(transport.requests[0].url?.path, "/api/v1/lyrics/file:f1")
        XCTAssertEqual(transport.requests[0].url?.query, "refresh=1")

        let repair = try await client.repairLibrary(dryRun: true, using: station)
        XCTAssertEqual(repair.status, "started")
        XCTAssertEqual(transport.requests[1].url?.path, "/api/library/repair")

        let jobs = try await client.migrationJobs(using: station)
        XCTAssertTrue(jobs.isEmpty)

        try await client.djSyncWork(tracks: [songJSON], revision: 1, using: station)
        XCTAssertEqual(transport.requests[3].url?.path, "/api/discovery/music/dj-work")
    }
}
