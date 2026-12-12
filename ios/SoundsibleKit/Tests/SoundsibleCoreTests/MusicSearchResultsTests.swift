import Foundation
import SoundsibleContract
import SoundsibleCore
import Testing

@Test func musicSearchCategoriesProjectOneRankedPage() throws {
    let page = try JSONDecoder().decode(Page.self, from: Data("""
    {"kind":"search","partial":true,"generated_at":1,"sections":[
        {"id":"albums","layout":"grid","cards":[{"ref":"catalog_album:al","title":"Album","actions":[]}]},
        {"id":"top","layout":"hero","cards":[{"ref":"catalog_artist:a","title":"Top","actions":[]}]},
        {"id":"artists","layout":"grid_round","cards":[
            {"ref":"catalog_artist:b","title":"Another artist","actions":[]},
            {"ref":"catalog_artist:a","title":"Top artist","actions":[]}
        ]},
        {"id":"songs","layout":"rows","total":10,"cards":[
            {"ref":"item:1","title":"Saved","actions":[]},
            {"ref":"catalog_track:2","title":"Second","actions":[]},
            {"ref":"catalog_track:3","title":"Third","actions":[]},
            {"ref":"catalog_track:4","title":"Fourth","actions":[]},
            {"ref":"catalog_track:5","title":"Fifth","actions":[]},
            {"ref":"catalog_track:6","title":"Sixth","actions":[]}
        ]}
    ]}
    """.utf8))

    let all = MusicSearchCategory.all.project(page)
    #expect(all.sections.map(\.id) == ["top", "songs", "albums", "artists"])
    #expect(all.sections[1].cards.count == 5)
    #expect(all.sections[1].total == 10)
    #expect(all.partial)

    let songs = try #require(MusicSearchCategory.songs.project(page).sections.first)
    #expect(songs.cards.map(\.ref) == ["item:1", "catalog_track:2", "catalog_track:3", "catalog_track:4",
                                      "catalog_track:5", "catalog_track:6"])
    let artists = try #require(MusicSearchCategory.artists.project(page).sections.first)
    #expect(artists.cards.map(\.title) == ["Top artist", "Another artist"])
    #expect(artists.layout == .gridRound)
    #expect(MusicSearchCategory.albums.project(page).sections.first?.cards.map(\.title) == ["Album"])

    var albumsOnly = page
    albumsOnly.sections = [page.sections[0]]
    let empty = MusicSearchCategory.songs.project(albumsOnly)
    #expect(empty.sections.isEmpty)
    #expect(empty.partial)
}
