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
