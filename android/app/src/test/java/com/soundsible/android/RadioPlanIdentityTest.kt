package com.soundsible.android

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class RadioPlanIdentityTest {
    @Test fun itemIdentityTravelsSeparatelyFromTheAudioChosenByThePlanner() {
        val item = JSONObject().put("id", "7N3rFdE3u3Y").put("youtube_id", "7N3rFdE3u3Y")
            .put("source", "preview").put("item_id", "stable-musical-item").put("title", "Autorretrato")
        val stream = RadioPlan.rows(JSONObject().put("items", JSONArray().put(item)), emptySet(), 1).getJSONObject(0)
        assertEquals("7N3rFdE3u3Y", stream.getString("id"))
        assertEquals("stable-musical-item", stream.getString("item_id"))
        item.put("source", "library").put("track_id", "downloaded-file")
        val file = RadioPlan.rows(JSONObject().put("items", JSONArray().put(item)), emptySet(), 1).getJSONObject(0)
        assertEquals("downloaded-file", file.getString("id"))
        assertEquals("stable-musical-item", file.getString("item_id"))
    }

    @Test fun preservesPreviewCoverAndSanitizesUnsafeUrls() {
        val withCover = JSONObject().put("id", "7N3rFdE3u3Y").put("youtube_id", "7N3rFdE3u3Y")
            .put("source", "preview").put("cover", "https://i.ytimg.com/vi/7N3rFdE3u3Y/hqdefault.jpg")
        val row1 = RadioPlan.rows(JSONObject().put("items", JSONArray().put(withCover)), emptySet(), 1).getJSONObject(0)
        assertEquals("https://i.ytimg.com/vi/7N3rFdE3u3Y/hqdefault.jpg", row1.getString("cover"))

        val withoutCover = JSONObject().put("id", "B1111111111").put("youtube_id", "B1111111111")
            .put("source", "preview")
        val row2 = RadioPlan.rows(JSONObject().put("items", JSONArray().put(withoutCover)), emptySet(), 1).getJSONObject(0)
        assertEquals("https://i.ytimg.com/vi/B1111111111/mqdefault.jpg", row2.getString("cover"))

        assertNull(StationArtwork.sanitizeCover("https://user:pass@example.com/art.jpg"))
        assertNull(StationArtwork.sanitizeCover("/api/auth/state"))
        assertEquals("/api/podcasts/artwork?url=https%3A%2F%2Fexample.com%2Fa.jpg",
            StationArtwork.sanitizeCover("/api/podcasts/artwork?url=https%3A%2F%2Fexample.com%2Fa.jpg"))
    }
}
