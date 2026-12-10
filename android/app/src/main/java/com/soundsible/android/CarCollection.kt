package com.soundsible.android

import com.soundsible.android.contract.CollectionSong
import com.soundsible.android.contract.Page
import com.soundsible.android.contract.SyncDocument
import org.json.JSONArray
import org.json.JSONObject
import java.util.Locale

/** Project account-owned rows from Sync. Home's content references come from Pages. */
internal class CarCollection(private val document: SyncDocument) {
    private val byRef = document.items.mapNotNull { song -> song.ref?.let { it to song } }.toMap()
    private val byItem = document.items.associateBy { it.itemId ?: it.id }
    private val bySource = document.items.associateBy { it.id }
    private val byFile = document.files.associateBy { it.id }
    private val songs = document.items.filter { it.inLibrary != false }

    fun root(home: Page): List<JSONObject> = buildList {
        add(folder("recently-played", "Recently Played"))
        if (home.sections.any { it.id == "recently_added" && it.cards.isNotEmpty() }) {
            add(folder("recently-added", "Recently Added"))
        }
        add(folder("favourites", "Favourites"))
        add(folder("playlists", "Playlists"))
        add(folder("podcasts", "Podcasts"))
        add(folder("radio", "Radio Seeds"))
        add(folder("all-tracks", "All Tracks"))
    }

    fun recentlyAdded(home: Page): List<JSONObject> = home.sections
        .firstOrNull { it.id == "recently_added" }?.cards.orEmpty()
        .mapNotNull { byRef[it.ref]?.let(::row) }

    fun resume(trackID: String, track: JSONObject?): List<JSONObject> = listOfNotNull(
        byFile[trackID]?.let(::fileRow) ?: (byItem[track?.optString("item_id")] ?: byItem[trackID] ?: bySource[trackID])?.let(::row)
        ?: track?.let(::previewRow)
    )

    private fun previewRow(track: JSONObject): JSONObject? {
        val ref = track.optString("media_ref")
        val video = track.optString("youtube_id").ifBlank { track.optString("id") }
        if (!Regex("catalog_track:[A-Za-z0-9._~-]{1,2048}").matches(ref) || !Regex("[A-Za-z0-9_-]{11}").matches(video)) return null
        return JSONObject().put("id", video).put("track_id", video).put("source", "preview")
            .put("title", track.optString("title")).put("artist", track.optString("artist")).put("album", track.optString("album"))
            .put("media_ref", ref).put("is_playable", true)
    }

    fun search(query: String): List<JSONObject> {
        val terms = query.lowercase(Locale.ROOT).split(Regex("\\s+"))
        return document.files.sortedByDescending { it.addedAt }.asSequence().filter { song ->
            val text = listOf(song.title, song.artist, song.album.orEmpty()).joinToString(" ").lowercase(Locale.ROOT)
            terms.all { it in text }
        }.take(200).map(::fileRow).toList()
    }

    fun children(parent: String): List<JSONObject>? = when {
        parent == "all-tracks" -> songs.map(::row)
        parent == "favourites" -> document.saved.filter { it.favourite }.mapNotNull { byItem[it.itemId]?.let(::row) }
        parent == "playlists" -> document.playlists.map { folder(it.ref, it.name) }
        parent == "podcasts" -> if (document.shows.isNotEmpty()) {
            document.shows.map { folder("podcast:${it.id}", it.title) }
        } else {
            document.files.filter { it.mediaKind == "podcast_episode" && !it.podcastFeedId.isNullOrBlank() }
                .distinctBy { it.podcastFeedId }.map { folder("podcast:${it.podcastFeedId}", it.album ?: it.title) }
        }
        parent == "radio" -> songs.filter { it.source != "preview" && it.mediaKind != "podcast_episode" }
            .map { row(it).put("kind", "radio_seed") }
        parent.startsWith("playlist:") -> document.playlists.firstOrNull { it.ref == parent }?.let { list ->
            list.itemIds?.mapNotNull { byItem[it]?.let(::row) } ?: list.items.mapNotNull { byRef[it]?.let(::row) }
        }
        parent.startsWith("podcast:") -> {
            val id = parent.removePrefix("podcast:")
            val episodes = document.files.filter { it.mediaKind == "podcast_episode" && it.podcastFeedId == id }
            if (episodes.isNotEmpty() || document.shows.any { it.id == id }) episodes.map(::fileRow) else null
        }
        else -> null
    }

    private fun row(song: CollectionSong): JSONObject = JSONObject()
        .put("id", song.itemId ?: song.id)
        .put("kind", song.mediaKind ?: "track")
        .put("track_id", song.id)
        .put("item_id", song.itemId)
        .put("source", song.source)
        .put("title", song.title)
        .put("artist", song.artist)
        .put("album", song.album)
        .put("subtitle", listOfNotNull(song.artist.takeIf(String::isNotBlank), song.album).joinToString(" - "))
        .put("duration_sec", song.duration)
        .put("podcast_feed_id", song.podcastFeedId)
        .put("podcast_episode_guid", song.podcastEpisodeGuid)
        .put("is_browsable", false)
        .put("is_playable", song.unavailable != true)
        .put("media_ref", song.ref)

    private fun fileRow(song: CollectionSong): JSONObject = row(song)
        .put("id", song.id)
        .put("exact_file", true)
        .put("media_ref", song.fileRef)

    private fun folder(id: String, title: String): JSONObject = JSONObject()
        .put("id", id).put("title", title).put("is_browsable", true).put("is_playable", false)

    companion object {
        fun page(rows: List<JSONObject>, page: Int, size: Int): JSONObject {
            val offset = (page.toLong() * size).coerceAtMost(rows.size.toLong()).toInt()
            return JSONObject().put("items", JSONArray(rows.subList(offset, minOf(offset + size, rows.size))))
                .put("total", rows.size)
        }
    }
}
