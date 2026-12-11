package com.soundsible.android

import com.soundsible.android.contract.Page
import com.soundsible.android.contract.SessionResponse
import com.soundsible.android.contract.SyncDocument
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class CarCollectionContractTest {
    private fun example(name: String): JSONObject {
        val source = checkNotNull(javaClass.classLoader?.getResourceAsStream("api/examples/$name.json"))
        return JSONObject(source.bufferedReader().use { it.readText() })
    }

    @Test
    fun decodesTheSameDocumentsAsSwift() {
        val page = Page.decode(example("pages-album"))
        assertEquals("catalog_album", page.kind)
        assertEquals(listOf("rows", "rail"), page.sections.map { it.layout })
        assertEquals("Queen", page.sections.last().title?.params?.get("artist"))
        assertEquals(223.0, page.sections.first().cards.first().playable?.duration)

        val session = SessionResponse.decode(example("session"))
        assertEquals(listOf(0L, 1L), session.contract.served)
        assertTrue("radio" in session.capabilities)
    }

    @Test
    fun aPlaylistUsesItsStableReferenceAndPagesItsOwnOccurrences() {
        val document = SyncDocument.decode(example("sync"))
        val library = CarCollection(document)
        val list = checkNotNull(library.children("playlists")).single()
        val ref = list.getString("id")
        val rows = checkNotNull(library.children(ref))
        val second = CarCollection.page(rows, 1, 1)

        assertEquals(document.playlists.single().ref, ref)
        assertEquals(2, second.getInt("total"))
        assertEquals(rows[1].getString("id"), second.getJSONArray("items").getJSONObject(0).getString("id"))
    }
}
