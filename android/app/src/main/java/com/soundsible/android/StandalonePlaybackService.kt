package com.soundsible.android

import android.app.PendingIntent
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import androidx.media3.common.AudioAttributes
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import androidx.media3.session.SessionCommand
import androidx.media3.session.SessionError
import androidx.media3.session.SessionResult
import com.google.common.util.concurrent.Futures
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

/** A local MediaSession. Its catalog and queue do not require a connection or a UI. */
@UnstableApi
class StandalonePlaybackService : MediaSessionService() {
    private lateinit var player: ExoPlayer
    private lateinit var session: MediaSession
    private lateinit var library: StandaloneLibrary
    private companion object {
        val journal = java.util.concurrent.Executors.newSingleThreadExecutor()
    }

    private fun persist(program: String?) {
        journal.execute {
            try { library.writeProgram(program) }
            catch (error: Exception) { android.util.Log.w("SoundsibleStandalone", "Playback checkpoint failed", error) }
        }
    }
    private val main = Handler(Looper.getMainLooper())
    private var continuation = ArrayDeque<String>()
    private val checkpoint = object : Runnable {
        override fun run() {
            if (!player.isPlaying) return
            save()
            main.postDelayed(this, 5_000)
        }
    }

    override fun onCreate() {
        super.onCreate()
        library = StandaloneLibrary.shared(applicationContext)
        player = ExoPlayer.Builder(this).build()
        player.setAudioAttributes(AudioAttributes.DEFAULT, true)
        player.setHandleAudioBecomingNoisy(true)
        restore()
        player.addListener(object : Player.Listener {
            override fun onEvents(player: Player, events: Player.Events) {
                if (events.containsAny(Player.EVENT_MEDIA_ITEM_TRANSITION, Player.EVENT_TIMELINE_CHANGED,
                    Player.EVENT_PLAY_WHEN_READY_CHANGED, Player.EVENT_POSITION_DISCONTINUITY,
                    Player.EVENT_SHUFFLE_MODE_ENABLED_CHANGED, Player.EVENT_REPEAT_MODE_CHANGED)) save()
                if (events.containsAny(Player.EVENT_MEDIA_ITEM_TRANSITION, Player.EVENT_PLAYBACK_STATE_CHANGED)) {
                    main.removeCallbacks(refill)
                    main.post(refill)
                }
                if (events.contains(Player.EVENT_IS_PLAYING_CHANGED)) {
                    main.removeCallbacks(checkpoint)
                    if (player.isPlaying) main.postDelayed(checkpoint, 5_000)
                }
            }
        })
        val activity = packageManager.getLaunchIntentForPackage(packageName)
        val builder = MediaSession.Builder(this, player).setCallback(callback)
        if (activity != null) builder.setSessionActivity(PendingIntent.getActivity(this, 0, activity, PendingIntent.FLAG_IMMUTABLE))
        session = builder.build()
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession = session

    private val callback = object : MediaSession.Callback {
        override fun onConnect(session: MediaSession, controller: MediaSession.ControllerInfo): MediaSession.ConnectionResult {
            val own = controller.uid == android.os.Process.myUid()
            val commands = MediaSession.ConnectionResult.DEFAULT_SESSION_COMMANDS.buildUpon()
            if (own) commands.add(ProgramQueue.command)
            val playerCommands = Player.Commands.Builder().addAllCommands().remove(Player.COMMAND_CHANGE_MEDIA_ITEMS)
            return MediaSession.ConnectionResult.AcceptedResultBuilder(session, controller)
                .setAvailableSessionCommands(commands.build()).setAvailablePlayerCommands(playerCommands.build()).build()
        }

        override fun onCustomCommand(session: MediaSession, controller: MediaSession.ControllerInfo,
            command: SessionCommand, args: Bundle) = Futures.immediateFuture(
            if (controller.uid != android.os.Process.myUid() || command != ProgramQueue.command) {
                SessionResult(SessionError.ERROR_PERMISSION_DENIED)
            } else {
                try {
                    execute(args)
                    SessionResult(SessionResult.RESULT_SUCCESS)
                } catch (_: Exception) {
                    SessionResult(SessionError.ERROR_BAD_VALUE)
                }
            }
        )
    }

    private fun execute(args: Bundle) {
        require(args.getLong("generation", -1) == 0L)
        when (args.getString("action")) {
            "queue" -> {
                val owner = requireNotNull(args.getString("replacement"))
                val rows = JSONArray(requireNotNull(args.getString("tracks")))
                val items = items(rows, owner, "context")
                val index = args.getInt("index", -1)
                require(index in items.indices)
                continuation = ProgramQueueWindow.staged.remove(owner) ?: ArrayDeque()
                player.shuffleModeEnabled = args.getBoolean("shuffle")
                player.setMediaItems(items, index, args.getLong("positionMs").coerceAtLeast(0))
                player.prepare()
                player.play()
            }
            "retireSource" -> {
                val id = requireNotNull(args.getString("id"))
                continuation = ArrayDeque(continuation.mapNotNull { payload ->
                    val rows = JSONArray(payload)
                    val kept = JSONArray()
                    for (index in 0 until rows.length()) {
                        val row = rows.getJSONObject(index)
                        if (row.getString("id") != id) kept.put(row)
                    }
                    kept.takeIf { it.length() > 0 }?.toString()
                })
                for (index in player.mediaItemCount - 1 downTo 0) {
                    if (player.getMediaItemAt(index).mediaId == id) player.removeMediaItem(index)
                }
                if (player.mediaItemCount == 0) closeProgram()
            }
            "stop" -> {
                require(args.getString("queueToken") == ProgramQueue.token(player))
                closeProgram()
            }
            else -> {
                ProgramQueue.edit(player, args, { rows -> items(rows, ProgramQueue.programToken(player), "manual") })
                if (args.getString("action") == "clearContext" || player.mediaItemCount == 0) continuation.clear()
            }
        }
        save()
    }

    private fun closeProgram() {
        continuation.clear()
        player.pause()
        player.stop()
        player.clearMediaItems()
        if (player.playerError != null) {
            player.prepare()
            player.stop()
        }
        player.shuffleModeEnabled = false
        player.repeatMode = Player.REPEAT_MODE_OFF
    }

    private fun items(rows: JSONArray, owner: String, lane: String): List<MediaItem> {
        require(rows.length() in 1..ProgramQueue.LIMIT)
        val program = owner.ifBlank { UUID.randomUUID().toString() }
        return (0 until rows.length()).map { index ->
            val row = rows.getJSONObject(index)
            require(row.getString("source") == "local")
            val id = row.getString("id")
            val file = requireNotNull(library.file(id))
            val release = ProgramRelease.read(row)
            val metadata = MediaMetadata.Builder()
                .setTitle(row.optString("title").take(512))
                .setArtist(row.optString("artist").take(512))
                .setAlbumTitle(row.optString("album").take(512))
                .setAlbumArtist(release.albumArtist)
                .setTrackNumber(release.trackNumber).setDiscNumber(release.discNumber).setReleaseYear(release.year)
                .setExtras(Bundle().apply {
                    putString(ProgramQueue.KEY, row.optString("key").ifBlank { UUID.randomUUID().toString() })
                    putString(ProgramQueue.PROGRAM, program)
                    putString(ProgramQueue.ITEM, id)
                    putString(ProgramQueue.SOURCE, "local")
                    putString(ProgramQueue.LANE, row.optString("lane", lane))
                }).build()
            MediaItem.Builder().setMediaId(id).setUri(Uri.fromFile(file)).setMediaMetadata(metadata).build()
        }
    }

    private val refill = Runnable(::fillQueue)

    private fun fillQueue() {
        if (continuation.isEmpty() || player.mediaItemCount == 0) return
        val ended = player.playbackState == Player.STATE_ENDED
        val previous = player.currentMediaItemIndex
        if (!ended && (!player.playWhenReady || player.shuffleModeEnabled || player.mediaItemCount - previous > 8)) return

        val page = JSONArray(continuation.first())
        val valid = JSONArray()
        for (index in 0 until page.length()) {
            val row = page.getJSONObject(index)
            if (library.file(row.getString("id")) != null) valid.put(row)
        }
        val pruneThrough = (previous - 32).coerceAtLeast(0)
        val pruned = (0 until pruneThrough).filter { ProgramQueue.lane(player, it) == "context" }
        if (!ended && player.mediaItemCount - pruned.size + valid.length() > ProgramQueue.LIMIT) return
        continuation.removeFirst()
        if (valid.length() == 0) {
            main.post(refill)
        } else {
            val next = items(valid, ProgramQueue.programToken(player), "context")
            if (ended) {
                player.setMediaItems(next, 0, 0)
                player.prepare()
            } else {
                for (index in pruned.asReversed()) player.removeMediaItem(index)
                player.addMediaItems(next)
            }
        }
        save()
    }

    private fun save() {
        if (player.mediaItemCount == 0) {
            persist(null)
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
            .put("repeat", player.repeatMode).put("next", JSONArray(continuation.toList()))
        persist(state.toString())
    }

    private fun restore() {
        val raw = runCatching { journal.submit<String?> { library.readProgram() }.get() }.getOrNull() ?: return
        try {
            val state = JSONObject(raw)
            val tracks = state.getJSONArray("tracks")
            val filtered = JSONArray()
            val selected = state.getInt("index")
            var position = -1
            for (index in 0 until tracks.length()) {
                val row = tracks.getJSONObject(index)
                if (library.file(row.getString("id")) == null) continue
                if (index == selected) position = filtered.length()
                filtered.put(row)
            }
            if (filtered.length() == 0) return
            val pending = state.optJSONArray("next") ?: JSONArray()
            continuation = ArrayDeque((0 until pending.length()).map { pending.getString(it) })
            player.shuffleModeEnabled = state.optBoolean("shuffle")
            player.repeatMode = state.optInt("repeat").coerceIn(Player.REPEAT_MODE_OFF, Player.REPEAT_MODE_ALL)
            player.setMediaItems(items(filtered, "", "context"), position.coerceAtLeast(0),
                if (position < 0) 0 else state.optLong("position").coerceAtLeast(0))
            player.prepare()
        } catch (_: Exception) {
            continuation.clear()
            persist(null)
        }
    }

    override fun onDestroy() {
        main.removeCallbacksAndMessages(null)
        save()
        session.release()
        player.release()
        super.onDestroy()
    }
}
