import SoundsibleCore
import Testing

@Test func collectionSearchNormalizesCompatibilityFormsAndKeepsMeaningfulMarks() {
    #expect(CollectionSearchPolicy.normalize("\u{FEFF}Ｂｊöｒｋ\u{00A0}Ø ß ς ﬃ\u{2029}") == "bjork o ss σ ffi")
    #expect(CollectionSearchPolicy.matches("и", fields: ["и"]))
    #expect(!CollectionSearchPolicy.matches("й", fields: ["и"]))
    #expect(!CollectionSearchPolicy.matches("か", fields: ["ガ"]))
    #expect(CollectionSearchPolicy.matches("カ", fields: ["ガ"]))
}

@Test func browseFilterKeepsOccurrencesAndUsesTheVisiblePlaybackIndex() {
    let source = [
        PlayableItem(id: "hidden", kind: "track", title: "Hidden"),
        PlayableItem(id: "repeat", kind: "track", title: "First copy", albumArtist: "Björk", isPlayable: true),
        PlayableItem(id: "other", kind: "track", title: "Unavailable", artist: "Björk"),
        PlayableItem(id: "repeat", kind: "track", title: "Second copy", album: "Björk", isPlayable: true),
    ]
    let filter = BrowseCollectionFilter(destination: "playlist:saved")
    let all = BrowseCollectionFilter.rows(source, filter: filter, text: " ")
    let visible = BrowseCollectionFilter.rows(source, filter: filter, text: "bjork")
    #expect(all.map(\.item) == source)
    #expect(visible.map(\.id) == Array(all.map(\.id).dropFirst()))
    #expect(visible.map(\.playbackIndex) == [0, 1, 2])
    #expect(visible.last?.item == source[3])
    let secondCopy = BrowseCollectionFilter.rows(source, filter: filter, text: "second")
    #expect(secondCopy.map(\.id) == [all[3].id])
    #expect(secondCopy.map(\.playbackIndex) == [0])
    #expect(BrowseCollectionFilter.rows(source, filter: filter, text: "no match").isEmpty)
}

@Test func browseFilterUsesTheFieldsOfTheCurrentCollection() {
    let source = [PlayableItem(id: "album:1", kind: "collection", title: "Debut", subtitle: "Björk")]
    #expect(BrowseCollectionFilter.rows(source, filter: .bookmarks, text: "debut bjork").count == 1)
    #expect(BrowseCollectionFilter.rows(source, filter: .names, text: "bjork").isEmpty)
    #expect(BrowseCollectionFilter.rows(source, filter: .shows, text: "bjork").count == 1)
    #expect(BrowseCollectionFilter.rows(source, filter: .episodes, text: "bjork").isEmpty)
    #expect(BrowseCollectionFilter.rows(source, filter: nil, text: "bjork").count == 1)
}
