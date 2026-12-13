import SoundsibleContract
import XCTest
@testable import SoundsibleCore

final class ContentContractTests: XCTestCase {
    private let origin = URL(string: "https://station.example")!

    private func client(_ transport: StubTransport) -> SoundsibleClient {
        SoundsibleClient(
            transport: transport,
            tokenStore: InMemoryTokenStore(connection: ServerConnection(baseURL: origin, token: "session"))
        )
    }

    func testSearchPreservesLiteralQueryCharacters() async throws {
        let transport = StubTransport(json: """
        {"kind":"search","sections":[{"id":"songs","layout":"rows","cards":[
          {"ref":"item:recording","title":"A+B & C","actions":["play"],
           "playable":{"ref":"item:recording","media":"/api/v1/media/item:recording"}}
        ]}],"partial":false,"generated_at":1}
        """)

        let page = try await client(transport).searchPage("A+B & C")

        XCTAssertEqual(transport.requests.first?.url?.absoluteString,
                       "https://station.example/api/v1/pages/search?q=A%2BB%20%26%20C")
        XCTAssertEqual(transport.requests.first?.value(forHTTPHeaderField: "X-Soundsible-Contract"), "1")
        XCTAssertEqual(page.sections.first?.cards.first?.playbackItem?.itemID, "recording")
    }

    func testYouTubePagesSendTypedModeAndDecodeExactPlayable() async throws {
        let exact = """
        {"kind":"search","sections":[{"id":"youtube_video","layout":"rows","cards":[
          {"ref":"catalog_track:preview","title":"Video","actions":["play","download"],
           "playable":{"ref":"catalog_track:preview","media":"/api/v1/media/catalog_track:preview",
                       "collection_keys":["yt:dQw4w9WgXcQ"]}}
        ]}],"partial":false,"generated_at":1}
        """
        let empty = #"{"kind":"search","sections":[],"partial":false,"generated_at":1}"#
        let transport = StubTransport([exact, empty].map { .init(status: 200, body: Data($0.utf8)) })
        let client = client(transport)

        let page = try await client.searchPage("dQw4w9WgXcQ", mode: .youtubeVideo)
        _ = try await client.searchPage("A+B & C", mode: .youtube)

        XCTAssertEqual(transport.requests.map { $0.url?.absoluteString }, [
            "https://station.example/api/v1/pages/search?q=dQw4w9WgXcQ&mode=youtube_video",
            "https://station.example/api/v1/pages/search?q=A%2BB%20%26%20C&mode=youtube",
        ])
        let card = try XCTUnwrap(page.sections.first?.cards.first)
        XCTAssertEqual(card.playbackItem?.id, "catalog_track:preview")
        XCTAssertEqual(card.playable?.collectionKeys, ["yt:dQw4w9WgXcQ"])
        XCTAssertTrue(card.actions.contains(.download))
    }

    func testYouTubeLinkRecognitionMatchesWebSearchFormats() {
        let id = "dQw4w9WgXcQ"
        let links = [
            " https://www.youtube.com/watch?v=\(id)&list=abc ",
            "https://music.youtube.com/watch?v=\(id)",
            "https://m.youtube.com/watch?v=\(id)",
            "https://youtu.be/\(id)?t=15",
            "https://youtube.com/shorts/\(id)/",
            "https://youtube.com/embed/\(id)",
            "https://youtube.com/live/\(id)",
        ]
        for link in links { XCTAssertEqual(YouTubeInput.videoID(link), id, link) }
        let otherInputs = [
            id, "Extremoduro", "ftp://youtube.com/watch?v=\(id)",
            "https://youtu.be.evil.test/\(id)",
            "https://user@youtube.com/watch?v=\(id)",
            "https://youtube.com/playlist?list=abc",
            "https://youtube.com/anything?v=\(id)",
            "https://youtu.be/\(id)/other",
        ]
        for input in otherInputs { XCTAssertNil(YouTubeInput.videoID(input), input) }
        XCTAssertEqual(YouTubeInput.videoID(id, allowVideoID: true), id)
        XCTAssertNil(YouTubeInput.videoID("abcdefghijé", allowVideoID: true))
    }

    func testPodcastsPageEncodesFiltersAndDecodesPartialResults() async throws {
        let transport = StubTransport(json: """
        {"kind":"podcasts","sections":[],"partial":true,"generated_at":1,
         "podcasts":{"country":"es","countries":["es","us"],"genres":[{"id":"123","name":"History"}],
                     "unavailable":["top_episodes"]}}
        """)

        let page = try await client(transport).podcastsPage(query: "A+B", country: "es", genre: "123")

        XCTAssertEqual(transport.requests.first?.url?.absoluteString,
                       "https://station.example/api/v1/pages/podcasts?q=A%2BB&country=es&genre=123")
        XCTAssertEqual(page.kind, .podcasts)
        XCTAssertEqual(page.podcasts?.country, "es")
        XCTAssertEqual(page.podcasts?.genres.first?.name, "History")
        XCTAssertEqual(page.podcasts?.unavailable, ["top_episodes"])
    }

    func testLyricsUsesExactRefAndDecodesStoredTiming() async throws {
        let transport = StubTransport(json: """
        {"status":"ready","lines":[{"time":2,"text":"First"},{"time":4,"text":"Second"}],
         "plain":"First\\nSecond","instrumental":false,"credit":"lrc.red",
         "timing_safe":false,"synced_duration":100,"offset_ms":1500}
        """)
        let document = try await client(transport).lyrics(ref: "file:~escaped")
        XCTAssertEqual(transport.requests.first?.url?.path, "/api/v1/lyrics/file:~escaped")
        XCTAssertEqual(transport.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer session")
        XCTAssertEqual(document.status, .ready)
        XCTAssertEqual(document.credit, "lrc.red")
        XCTAssertFalse(document.timingEditable)
        XCTAssertEqual(document.plain, "First\nSecond")
        XCTAssertNil(document.activeLineIndex(at: 3.49, mediaDuration: 120))
        XCTAssertEqual(document.activeLineIndex(at: 3.5, mediaDuration: 120), 0)
        XCTAssertEqual(document.activeLineIndex(at: 5.5, mediaDuration: 120), 1)
        XCTAssertEqual(document.seekTime(forLineAt: 1, mediaDuration: 120), 5.5)
        XCTAssertNil(document.seekTime(forLineAt: 2, mediaDuration: nil))
    }

    func testLyricsPendingResponseUsesStationContract() async throws {
        let transport = StubTransport(status: 202, json: """
        {"status":"pending","lines":[],"plain":null,"instrumental":false,"credit":null,
         "timing_safe":true,"synced_duration":null,"offset_ms":null}
        """)
        let document = try await client(transport).lyrics(ref: "catalog_track:preview")
        XCTAssertEqual(document.status, .pending)
        XCTAssertTrue(document.lines.isEmpty)
        XCTAssertNil(document.activeLineIndex(at: 0, mediaDuration: nil))
    }

    func testLyricsNoMatchDecodesSeparatelyFromOutage() async throws {
        let transport = StubTransport(json: """
        {"status":"not_found","lines":[],"plain":null,"instrumental":false,"credit":null,
         "timing_safe":true,"synced_duration":null,"offset_ms":null}
        """)
        let document = try await client(transport).lyrics(ref: "file:unmatched")
        XCTAssertEqual(document.status, .notFound)
    }

    func testLyricsTimingUsesMeasuredDurationAndClampsNegativeSeek() {
        let line = LyricsLine(time: 1, text: "First")
        let original = LyricsDocument(.init(status: .ready, lines: [line], instrumental: false,
                                           timingSafe: true, syncedDuration: 100))
        XCTAssertEqual(original.activeLineIndex(at: 1, mediaDuration: 103), 0)
        XCTAssertNil(original.activeLineIndex(at: 1, mediaDuration: 103.01))
        XCTAssertNil(original.seekTime(forLineAt: 0, mediaDuration: 103.01))
        XCTAssertEqual(original.seekTime(forLineAt: 0, mediaDuration: nil), 1)
        let calibrated = LyricsDocument(.init(status: .ready, lines: [line], instrumental: false,
                                             timingSafe: false, syncedDuration: 100, offsetMs: -1500))
        XCTAssertEqual(calibrated.seekTime(forLineAt: 0, mediaDuration: 120), 0)
        XCTAssertEqual(calibrated.activeLineIndex(at: 0, mediaDuration: 120), 0)
    }

    func testLyricsOffsetResetSendsExplicitNullForThePlaybackRef() async throws {
        let transport = StubTransport(json: #"{"offset_ms":null}"#)
        let station = ServerConnection(baseURL: origin, token: "session")
        let saved = try await client(transport).setLyricsOffset(nil, ref: "file:~escaped", using: station)

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "PUT")
        XCTAssertEqual(request.url?.path, "/api/v1/lyrics/file:~escaped/offset")
        let body = try XCTUnwrap(request.httpBody)
        XCTAssertEqual(String(decoding: body, as: UTF8.self), #"{"offset_ms":null}"#)
        XCTAssertNil(saved)
    }

    func testLyricsCalibrationAndResetChangeTimingTrust() {
        let line = LyricsLine(time: 1, text: "First")
        var document = LyricsDocument(.init(status: .ready, lines: [line], instrumental: false,
                                            timingEditable: true, timingSafe: false, syncedDuration: 100))
        XCTAssertTrue(document.timingEditable)
        XCTAssertFalse(document.timingTrusted(120))
        XCTAssertEqual(LyricsTimingPolicy.lyricCalibrationOffset(position: 2, lineTime: line.time), 750)
        XCTAssertEqual(LyricsTimingPolicy.lyricCalibrationOffset(position: 0, lineTime: 0.0005), -250)

        document.applySavedOffset(0)
        XCTAssertTrue(document.timingTrusted(120))
        XCTAssertEqual(document.seekTime(forLineAt: 0, mediaDuration: 120), 1)
        document.applySavedOffset(nil)
        XCTAssertFalse(document.timingTrusted(120))
        XCTAssertNil(document.seekTime(forLineAt: 0, mediaDuration: 120))
    }

    func testPodcastCardsKeepPodcastControlsAndDoNotSeedRadio() throws {
        let ref = "episode:token"
        let card = Card(ref: ref, title: "Episode", playable: Playable(ref: ref, media: MediaAccess.prefix + ref),
                        actions: [.play])
        let item = try XCTUnwrap(card.playbackItem)
        XCTAssertEqual(item.kind, "podcast_episode")
        XCTAssertNil(item.radioRef)
    }

    func testMediaKeyIsReusedAndStaysInsideTheMediaChannel() async throws {
        let transport = StubTransport(json: #"{"key":"media"}"#)
        let client = client(transport)
        async let first = client.mediaAccess()
        async let second = client.mediaAccess()

        let (one, two) = try await (first, second)

        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(transport.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer session")
        let path = "/api/v1/media/episode:signed"
        XCTAssertEqual(one.url(for: path)?.absoluteString, "https://station.example\(path)?key=media")
        XCTAssertEqual(two.url(for: path), one.url(for: path))
        for unsafe in [
            "https://other.example\(path)", "//other.example\(path)",
            "/api/v1/media/../commands/save", "/api/v1/media/%2e%2e/session",
            "\(path)?key=replacement",
        ] {
            XCTAssertNil(one.url(for: unsafe))
        }
    }

    func testEpisodePageLoadsItsCursorAndAppendsOnlyNewCards() async throws {
        let transport = StubTransport(json: """
        {"kind":"show","ref":"show:feed","sections":[{"id":"episodes","layout":"rows","cards":[
          {"ref":"episode:first","title":"First","actions":["play"]},
          {"ref":"episode:second","title":"Second","actions":["play"]}
        ]}],"partial":false,"generated_at":2}
        """)
        let initial = Page(
            kind: .show, ref: "show:feed", sections: [
                PageSection(id: "episodes", layout: .rows, cards: [
                    Card(ref: "episode:first", title: "First", actions: [.play]),
                ]),
            ], cursor: "42", partial: false, generatedAt: 1
        )

        let next = try await client(transport).page(ref: "show:feed", cursor: initial.cursor)
        let page = initial.appending(next)

        XCTAssertEqual(transport.requests.first?.url?.absoluteString,
                       "https://station.example/api/v1/pages/show:feed?cursor=42")
        XCTAssertEqual(page.sections.first?.cards.map(\.ref), ["episode:first", "episode:second"])
        XCTAssertNil(page.cursor)
    }

    func testCatalogDownloadDecodesChoicesAndConfirmsTheExactSelection() async throws {
        let review = """
        {"verb":"download","ref":"catalog_track:recording","status":"needs_review","download_candidates":[
          {"video_id":"dQw4w9WgXcQ","title":"Studio","channel":"Artist","selection":"studio-selection"},
          {"video_id":"abcdefghijk","title":"Live","channel":"Festival","selection":"live-selection"}
        ]}
        """
        let queued = #"{"verb":"confirm_catalog_download","ref":"catalog_track:recording","status":"queued"}"#
        let transport = StubTransport([review, queued].map { .init(status: 200, body: Data($0.utf8)) })
        let client = client(transport)
        let ref = "catalog_track:recording"

        let result = try await client.sendCommand(.download, CommandRequest(ref: ref))
        XCTAssertEqual(result.status, .needsReview)
        let choices = try XCTUnwrap(result.downloadCandidates)
        XCTAssertEqual(choices.map(\.title), ["Studio", "Live"])
        XCTAssertEqual(choices.map(\.channel), ["Artist", "Festival"])

        let choice = try XCTUnwrap(choices.last)
        let confirmed = try await client.sendCommand(
            .confirmCatalogDownload, CommandRequest(ref: ref, downloadSelection: choice.selection)
        )
        XCTAssertEqual(confirmed.status, .queued)
        XCTAssertEqual(transport.requests.map { $0.url?.path }, [
            "/api/v1/commands/download", "/api/v1/commands/confirm_catalog_download",
        ])
        let first = try XCTUnwrap(transport.requests.first?.httpBody)
        XCTAssertNil(try JSONDecoder().decode(CommandRequest.self, from: first).downloadSelection)
        let second = try XCTUnwrap(transport.requests.last?.httpBody)
        let request = try JSONDecoder().decode(CommandRequest.self, from: second)
        XCTAssertEqual(request.ref, ref)
        XCTAssertEqual(request.downloadSelection, "live-selection")
    }

    func testLegacyCatalogDownloadReviewHasNoConfirmableSelection() async throws {
        let transport = StubTransport(json: #"{"verb":"download","ref":"catalog_track:recording","status":"needs_review"}"#)
        let result = try await client(transport).sendCommand(.download, CommandRequest(ref: "catalog_track:recording"))

        XCTAssertEqual(result.status, .needsReview)
        XCTAssertNil(result.downloadCandidates)
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testPodcastCommandNamesTheShowAndKeepsTheIdempotencyKey() async throws {
        let transport = StubTransport(json: #"{"verb":"subscribe","ref":"show:feed","status":"done"}"#)
        let key = UUID()

        let result = try await client(transport).sendCommand(
            .subscribe, CommandRequest(ref: "show:feed"), idempotencyKey: key
        )

        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(transport.requests.first?.url?.path, "/api/v1/commands/subscribe")
        XCTAssertEqual(transport.requests.first?.httpMethod, "POST")
        XCTAssertEqual(transport.requests.first?.value(forHTTPHeaderField: "Idempotency-Key"), key.uuidString)
        let data = try XCTUnwrap(transport.requests.first?.httpBody)
        XCTAssertEqual(try JSONDecoder().decode(CommandRequest.self, from: data).ref, "show:feed")
    }
}
