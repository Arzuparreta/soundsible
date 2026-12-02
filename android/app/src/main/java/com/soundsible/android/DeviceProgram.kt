package com.soundsible.android

import android.net.Uri
import android.os.Bundle
import android.os.Handler
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import org.json.JSONArray
import org.json.JSONObject
import java.io.FileNotFoundException
import java.util.UUID
import java.util.concurrent.Executors

/** Resolves the private library and journals the device programme off the player looper. */
@UnstableApi
internal class DeviceProgram(private val library: DeviceLibrary, val generation: Long) {
    companion object {
        const val SCHEME = "soundsible-device"
        // Shared by successive service instances so the final write precedes a new restore.
        private val journal = Executors.newSingleThreadExecutor()

        const val READY_GENERATION = "deviceReadyGeneration"
        val commands = setOf("queue", "play", "select", "move", "remove", "append", "insertAfter",
            "clearManual", "clearContext", "retry", "stop", "skip", "retireSource")
    }

    private fun persist(program: () -> String?) {
        journal.execute {
            try { library.writeProgram(program()) }
            catch (error: Exception) { android.util.Log.w("SoundsibleDevice", "Playback checkpoint failed", error) }
        }
    }

    fun resolve(uri: Uri): Uri {
        if (uri.getQueryParameter("generation")?.toLongOrNull() != generation) throw FileNotFoundException()
        return Uri.fromFile(uri.host?.let(library::file) ?: throw FileNotFoundException())
    }

    fun items(rows: JSONArray, owner: String, lane: String): List<MediaItem> {
        require(rows.length() in 1..ProgramQueue.LIMIT)
        val program = owner.ifBlank { UUID.randomUUID().toString() }
        return (0 until rows.length()).map { index ->
            val row = rows.getJSONObject(index)
            require(row.getString("source") == "local")
            val id = row.getString("id")
            require(library.file(id) != null)
            val release = ProgramRelease.read(row)
            val metadata = MediaMetadata.Builder()
                .setTitle(row.optString("title").take(512))
                .setArtist(row.optString("artist").take(512))
                .setAlbumTitle(row.optString("album").take(512))
                .setAlbumArtist(release.albumArtist)
                .setArtworkUri(library.artwork(id)?.let { ProgramArtwork.deviceUri(generation, id) })
                .setTrackNumber(release.trackNumber).setDiscNumber(release.discNumber).setReleaseYear(release.year)
                .setExtras(Bundle().apply {
                    putString(ProgramQueue.KEY, row.optString("key").ifBlank { UUID.randomUUID().toString() })
                    putString(ProgramQueue.PROGRAM, program)
                    putString(ProgramQueue.ITEM, id)
                    putString(ProgramQueue.SOURCE, "local")
                    putString(ProgramQueue.LANE, row.optString("lane", lane))
                }).build()
            MediaItem.Builder().setMediaId(id).setUri(Uri.Builder().scheme(SCHEME).authority(id).appendQueryParameter("generation", generation.toString()).build()).setMediaMetadata(metadata).build()
        }
    }

    fun save(player: Player, pages: List<String>, retired: List<String>) {
        if (player.mediaItemCount == 0) {
            persist { null }
            return
        }
        val rows = JSONArray()
        for (index in 0 until player.mediaItemCount) {
            val item = player.getMediaItemAt(index)
            val metadata = item.mediaMetadata
            rows.put(JSONObject().put("id", item.mediaId).put("source", "local")
                .put("key", ProgramQueue.key(player, index)).put("lane", ProgramQueue.lane(player, index))
                .put("title", metadata.title?.toString()).put("artist", metadata.artist?.toString())
                .put("album", metadata.albumTitle?.toString()).put("album_artist", metadata.albumArtist?.toString())
                .put("track_number", metadata.trackNumber).put("disc_number", metadata.discNumber)
                .put("year", metadata.releaseYear))
        }
        val state = JSONObject().put("tracks", rows).put("index", player.currentMediaItemIndex)
            .put("position", player.currentPosition).put("shuffle", player.shuffleModeEnabled)
            .put("repeat", player.repeatMode)
        persist { state.put("next", JSONArray(pages)).put("retired", JSONArray(retired)).toString() }
    }

    data class Saved(
        val items: List<MediaItem>, val owner: String, val index: Int, val position: Long,
        val shuffle: Boolean, val repeat: Int, val pages: ArrayDeque<String>, val retired: MutableSet<String>,
    )

    fun restore(main: Handler, apply: (Saved?) -> Unit) {
        journal.execute {
            val saved = runCatching { library.readProgram()?.let(::decode) }.getOrNull()
            main.post { apply(saved) }
        }
    }

    private fun decode(raw: String): Saved? {
        val state = JSONObject(raw)
        val rows = state.getJSONArray("tracks")
        val kept = JSONArray()
        var selection = -1
        for (index in 0 until rows.length()) {
            val row = rows.getJSONObject(index)
            if (library.file(row.getString("id")) == null) continue
            if (index == state.getInt("index")) selection = kept.length()
            kept.put(row)
        }
        if (kept.length() == 0) return null
        val owner = UUID.randomUUID().toString()
        val pending = state.optJSONArray("next") ?: JSONArray()
        val retired = state.optJSONArray("retired") ?: JSONArray()
        return Saved(items(kept, owner, "context"), owner, selection.coerceAtLeast(0),
            if (selection < 0) 0 else state.optLong("position").coerceAtLeast(0),
            state.optBoolean("shuffle"), state.optInt("repeat").coerceIn(Player.REPEAT_MODE_OFF, Player.REPEAT_MODE_ALL),
            ArrayDeque((0 until pending.length()).map { pending.getString(it) }),
            (0 until retired.length()).mapTo(mutableSetOf()) { retired.getString(it) })
    }
}
