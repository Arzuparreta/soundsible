import Foundation
import SoundsibleCore
import Testing

struct SpokenNameMatchTests {
    private typealias Candidate = SpokenNameMatch.Candidate<String>

    private let playlists: [Candidate] = [
        Candidate(id: "rock", name: "Rock en español"),
        Candidate(id: "rock-80", name: "Rock de los 80"),
        Candidate(id: "chill", name: "Chill"),
        Candidate(id: "gym", name: "Gym 🏋️ mix"),
        Candidate(id: "acdc", name: "AC/DC essentials"),
    ]

    @Test func exactNameWinsWhateverTheAccentsOrCase() {
        #expect(SpokenNameMatch.best("rock en espanol", in: playlists) == "rock")
        #expect(SpokenNameMatch.best("ROCK EN ESPAÑOL", in: playlists) == "rock")
        #expect(SpokenNameMatch.best("chill", in: playlists) == "chill")
    }

    @Test func punctuationAndSymbolsDoNotBlockAMatch() {
        #expect(SpokenNameMatch.best("ac dc essentials", in: playlists) == "acdc")
        #expect(SpokenNameMatch.best("gym mix", in: playlists) == "gym")
    }

    @Test func aPrefixOrAContainedNameRanksBelowAnExactOne() {
        let ranked = SpokenNameMatch.rank("rock", in: playlists)
        #expect(Set(ranked) == ["rock", "rock-80"])
        // Same score, so the shorter name comes first.
        #expect(ranked.first == "rock-80")
        #expect(SpokenNameMatch.best("la lista chill", in: playlists) == "chill")
    }

    @Test func sharedWordsNeedAtLeastHalfThePhrase() {
        #expect(SpokenNameMatch.best("rock de los ochenta", in: playlists) == "rock-80")
        #expect(SpokenNameMatch.rank("jazz para cenar", in: playlists).isEmpty)
        #expect(SpokenNameMatch.rank("   ", in: playlists).isEmpty)
    }

    @Test func theDetailDisambiguatesNamesThatRepeat() {
        let albums = [
            Candidate(id: "greatest-queen", name: "Greatest Hits", detail: "Queen"),
            Candidate(id: "greatest-abba", name: "Greatest Hits", detail: "ABBA"),
        ]
        #expect(SpokenNameMatch.best("greatest hits abba", in: albums) == "greatest-abba")
        #expect(SpokenNameMatch.best("abba greatest hits", in: albums) == "greatest-abba")
        // Without the detail, the order of the collection decides.
        #expect(SpokenNameMatch.best("greatest hits", in: albums) == "greatest-queen")
    }

    @Test func articlesAroundAnArtistStillFindIt() {
        let artists = [
            Candidate(id: "beatles", name: "The Beatles"),
            Candidate(id: "beach", name: "The Beach Boys"),
        ]
        #expect(SpokenNameMatch.best("beatles", in: artists) == "beatles")
        #expect(SpokenNameMatch.best("los beatles", in: artists) == "beatles")
    }

    @Test func limitCapsTheResult() {
        #expect(SpokenNameMatch.rank("rock", in: playlists, limit: 1).count == 1)
        #expect(SpokenNameMatch.rank("rock", in: playlists, limit: 0).isEmpty)
    }
}
