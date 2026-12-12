import Foundation
import SoundsibleCore
import Testing

struct RecentMusicSearchesTests {
    @Test func submittedMusicUsesTrimmedMostRecentSpellingAndEightSlots() {
        var history = RecentMusicSearches()
        for index in 1...9 { history.commit("Artist \(index)") }
        history.commit("  artist 2\n")

        #expect(history.queries == ["artist 2"] + (3...9).reversed().map { "Artist \($0)" })
        history.remove("Artist 2")
        #expect(history.queries.first == "artist 2")
        history.remove("artist 2")
        #expect(history.queries.first == "Artist 9")
    }

    @Test func excludesShortInputsAndYouTubeSearches() {
        var history = RecentMusicSearches()
        for query in ["  ", " a ", "YT: live session", "https://youtu.be/dQw4w9WgXcQ",
                      "https://music.youtube.com/watch?v=dQw4w9WgXcQ",
                      "https://www.youtube.com/shorts/dQw4w9WgXcQ/"] {
            history.commit(query)
        }
        #expect(history.queries.isEmpty)

        history.commit("dQw4w9WgXcQ")
        history.commit("  🎵  ")
        #expect(history.queries == ["🎵", "dQw4w9WgXcQ"])
    }

    @Test func disablingErasesHistoryAndThePreferenceSurvivesPersistence() throws {
        var history = RecentMusicSearches()
        history.commit("Marea")
        history.clear()
        #expect(history.enabled)
        #expect(history.queries.isEmpty)
        history.commit("Marea")
        history.setEnabled(false)
        history.commit("Extremoduro")

        let stored = try JSONEncoder().encode(history)
        var restored = try JSONDecoder().decode(RecentMusicSearches.self, from: stored)
        #expect(!restored.enabled)
        #expect(restored.queries.isEmpty)
        restored.setEnabled(true)
        #expect(restored.queries.isEmpty)
    }
}
