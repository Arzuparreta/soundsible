package com.soundsible.android

import android.content.Context
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import androidx.media3.common.*
import androidx.media3.common.util.UnstableApi
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import org.json.JSONObject
import org.json.JSONArray
import androidx.media3.session.SessionResult
import androidx.media3.session.SessionError
import org.webrtc.AudioTrackSink
import org.webrtc.PeerConnection
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.Executors

/** Live has one MediaSession/focus owner. Received PCM never enters the programme tap. */
@UnstableApi
internal class NativeLivePlayer(
    private val context: Context,
    private val connection: EngineConnection,
    room: JSONObject,
    private val changed: (JSONObject) -> Unit = {},
) : SimpleBasePlayer(Looper.getMainLooper()) {
    private var room = JSONObject(room.toString())
    private var programme: JSONObject? = null
    private var messages = JSONArray()
    @Volatile private var socket: NativeCommunitySocket? = null
    @Volatile private var socketPeer: LivePeer? = null
    private val epoch = connection.generation
    private val main = Handler(applicationLooper)
    private val worker = Executors.newSingleThreadExecutor { task -> Thread(task, "soundsible-live-listener").apply { isDaemon = true } }
    @Volatile private var peer: LivePeer? = null
    private var requested = false
    private var suppressed = false
    private var duck = 1f
    private var volumeValue = 1f
    private var state = Player.STATE_IDLE
    @Volatile private var closed = false
    private var failure: PlaybackException? = null
    private var reason = Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST
    private var startedAt = 0L
    private val mediaHealth = LiveMediaHealth()
    private var receivedPackets = 0L
    private val mediaProbe = object : Runnable {
        override fun run() {
            val selectedPeer = peer ?: return
            if (!current() || state != Player.STATE_READY) return
            val active = requested && !suppressed
            if (active) worker.execute {
                selectedPeer.sampleReceivedPackets { packets -> main.post {
                    if (current() && peer === selectedPeer) receivedPackets = packets
                } }
            }
            when (mediaHealth.observe(android.os.SystemClock.elapsedRealtime(), receivedPackets, active)) {
                LiveMediaHealth.State.HEALTHY -> reconnect.connected()
                LiveMediaHealth.State.STALLED -> {
                    selectedPeer.diagnostic("rtp.stalled") { JSONObject().put("packetsReceived", receivedPackets) }
                    state = Player.STATE_BUFFERING
                    gain(); changed(snapshot()); invalidateState()
                    reconnect.lost()
                    return
                }
                LiveMediaHealth.State.WAITING -> if (!active) reconnect.connected()
            }
            main.postDelayed(this, 1000)
        }
    }
    private val reconnect = LiveReconnect(main, { current() && peer != null }, {
        restartOutput()
    }, {
        stopOutput()
        failure = PlaybackException("Live recovery exhausted", null, PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED)
        changed(snapshot()); invalidateState()
    })
    private val leaseExpired = Runnable {
        if (current() && socket?.connected() != true) {
            stopOutput()
            failure = PlaybackException("Live room connection lost", null, PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED)
            changed(snapshot()); invalidateState()
        }
    }
    private val artWorker = java.util.concurrent.ThreadPoolExecutor(1, 1, 0, java.util.concurrent.TimeUnit.MILLISECONDS, java.util.concurrent.ArrayBlockingQueue<Runnable>(1))
    private val publicArtwork = LiveArtwork(room.optString("api_url").ifBlank { room.getString("socket_url") }, room.getString("id"), connection, epoch)
    private var artworkUrl: String? = null
    private var artworkRevision = 0L
    private val attributes = AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MUSIC).build()
    private val focus = ProgramAudioFocus(context, main, ::focusChanged) { setRequested(false, Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_BECOMING_NOISY) }
    private val reset: () -> Unit = { main.post { if (!closed) stopOutput() } }
    private var item = MediaItem.Builder().setMediaId("soundsible:live:${room.getString("id")}").setMediaMetadata(
        MediaMetadata.Builder().setTitle(room.optString("title")).setArtist(room.optJSONObject("host")?.optString("display_name").orEmpty())
            .setIsPlayable(true).setExtras(android.os.Bundle().apply {
                putString(ProgramQueue.SOURCE, "live"); putString(ProgramQueue.KEY, "live:${room.getString("id")}")
                putString(ProgramQueue.PROGRAM, "live:${room.getString("id")}")
            }).build()).build()
    init { connection.resetListeners.add(reset) }
    override fun getState(): State = State.Builder()
        .setAvailableCommands(Player.Commands.Builder().addAll(Player.COMMAND_PLAY_PAUSE, Player.COMMAND_PREPARE,
            Player.COMMAND_STOP, Player.COMMAND_RELEASE, Player.COMMAND_GET_CURRENT_MEDIA_ITEM,
            Player.COMMAND_GET_TIMELINE, Player.COMMAND_GET_METADATA, Player.COMMAND_GET_VOLUME,
            Player.COMMAND_SET_VOLUME, Player.COMMAND_GET_AUDIO_ATTRIBUTES, Player.COMMAND_SET_MEDIA_ITEM, Player.COMMAND_CHANGE_MEDIA_ITEMS).build())
        .setPlaylist(listOf(MediaItemData.Builder(item.mediaId).setMediaItem(item).setIsSeekable(false).setIsDynamic(true).build()))
        .setCurrentMediaItemIndex(0).setPlaybackState(state).setPlayWhenReady(requested, reason)
        .setPlaybackSuppressionReason(if (suppressed) Player.PLAYBACK_SUPPRESSION_REASON_TRANSIENT_AUDIO_FOCUS_LOSS else Player.PLAYBACK_SUPPRESSION_REASON_NONE)
        .setAudioAttributes(attributes).setVolume(volumeValue).setPlayerError(failure)
        .setContentPositionMs { if (startedAt == 0L) 0L else (android.os.SystemClock.elapsedRealtime() - startedAt).coerceAtLeast(0) }
        .build()
    fun snapshot(): JSONObject = JSONObject().put("generation", epoch).put("connected", state == Player.STATE_READY && socket?.connected() == true)
        .put("session", JSONObject(room.toString()).apply { for (key in listOf("host_token", "publish_token", "whip_url", "socket_url", "stream_path", "api_url", "guest_name")) remove(key) })
        .put("program", programme ?: JSONObject.NULL).put("messages", messages).put("playing", requested && !suppressed && state == Player.STATE_READY).put("volume", volumeValue)
    private fun socketEvent(event: String, payload: JSONObject) {
        when (event) {
            io.socket.client.Socket.EVENT_CONNECT -> main.removeCallbacks(leaseExpired)
            io.socket.client.Socket.EVENT_DISCONNECT, io.socket.client.Socket.EVENT_CONNECT_ERROR -> {
                main.removeCallbacks(leaseExpired); main.postDelayed(leaseExpired, 10000)
            }
            "session_snapshot", "session_updated" -> payload.optJSONObject("session")?.takeIf { it.optString("id") == room.getString("id") }?.let {
                room = JSONObject(room.toString()).apply { for (key in listOf("title", "status", "listener_count", "updated_at")) if (it.has(key)) put(key, it.get(key)) }
                it.optJSONObject("program")?.let { next -> programme = next }
            }
            "program_event" -> if (payload.optLong("seq", -1) > (programme?.optLong("seq", -1) ?: -1)) programme = payload
            "presence" -> if (payload.optString("session_id") == room.getString("id")) room = JSONObject(room.toString()).put("listener_count", payload.optInt("listener_count"))
            "chat_message" -> if (payload.optString("session_id") == room.getString("id") && payload.toString().length <= 4096) {
                val retained = JSONArray()
                for (index in maxOf(0, messages.length() - 99) until messages.length()) retained.put(messages.get(index))
                retained.put(payload); messages = retained
            }
            "session_ended" -> { if (payload.optString("session_id") == room.getString("id")) stopOutput(); return }
        }
        val primary = programme?.optJSONObject("primary")
        val nextArtwork = primary?.optString("artwork_url")?.takeIf { it.startsWith("https://") }
        if (nextArtwork != artworkUrl) {
            artworkUrl = nextArtwork
            val revision = ++artworkRevision
            item = item.buildUpon().setMediaMetadata(item.mediaMetadata.buildUpon().setArtworkData(null, MediaMetadata.PICTURE_TYPE_FRONT_COVER).build()).build()
            if (nextArtwork != null) try {
                artWorker.queue.clear()
                artWorker.execute {
                    val bytes = runCatching { publicArtwork.download(nextArtwork) }.getOrNull()
                    main.post {
                        if (current() && artworkRevision == revision && bytes != null) {
                            item = item.buildUpon().setMediaMetadata(item.mediaMetadata.buildUpon().setArtworkData(bytes, MediaMetadata.PICTURE_TYPE_FRONT_COVER).build()).build()
                            invalidateState()
                        }
                    }
                }
            } catch (_: java.util.concurrent.RejectedExecutionException) { /* A newer artwork observation supersedes this one. */ }
        }
        item = item.buildUpon().setMediaMetadata(item.mediaMetadata.buildUpon()
            .setTitle(primary?.optString("title")?.takeIf { it.isNotBlank() } ?: room.optString("title"))
            .setArtist(primary?.optString("artist")?.takeIf { it.isNotBlank() } ?: room.optJSONObject("host")?.optString("display_name").orEmpty()).build()).build()
        changed(snapshot()); invalidateState()
    }
    fun chat(text: String): ListenableFuture<SessionResult> {
        val clean = text.trim()
        if (!current() || socket?.connected() != true || clean.isEmpty() || clean.length > 500) return Futures.immediateFuture(SessionResult(SessionError.ERROR_BAD_VALUE))
        socket?.emit("chat_message", JSONObject().put("text", clean)); return Futures.immediateFuture(SessionResult(SessionResult.RESULT_SUCCESS))
    }
    private fun current() = !closed && connection.permitsStation(epoch)
    private fun audible() = requested && !suppressed && state == Player.STATE_READY && current()
    private fun gain() {
        peer?.diagnostic("listener.gain") { JSONObject().put("requested", requested).put("suppressed", suppressed)
            .put("state", state).put("volume", volumeValue).put("duck", duck) }
        peer?.setVolume(if (audible()) (volumeValue * duck).toDouble() else 0.0)
    }
    private fun setRequested(value: Boolean, changeReason: Int) {
        requested = value && current() && failure == null; reason = changeReason
        suppressed = false; duck = 1f
        if (requested && !focus.acquire()) { requested = false; reason = Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_FOCUS_LOSS; focus.abandon() }
        else if (!requested) focus.abandon()
        gain(); changed(snapshot()); invalidateState()
    }
    private fun focusChanged(change: Int) {
        peer?.diagnostic("listener.focus") { JSONObject().put("change", change) }
        when (change) {
            AudioManager.AUDIOFOCUS_GAIN -> { suppressed = false; duck = 1f }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> suppressed = true
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> duck = .2f
            AudioManager.AUDIOFOCUS_LOSS -> { setRequested(false, Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_FOCUS_LOSS); return }
        }
        gain(); invalidateState()
    }
    override fun handlePrepare(): ListenableFuture<*> {
        if (!current() || peer != null && failure == null) return Futures.immediateVoidFuture()
        reconnect.cancel()
        return restartOutput()
    }
    private fun restartOutput(): ListenableFuture<*> {
        main.removeCallbacks(mediaProbe)
        val previous = peer; peer = null
        previous?.cancel()
        val previousSocket = socket; socket = null
        previousSocket?.cancel()
        if (previous != null || previousSocket != null) worker.execute {
            previousSocket?.close()
            if (socketPeer === previous) { socket?.close(); socket = null; socketPeer = null }
            previous?.close()
        }
        failure = null; state = Player.STATE_BUFFERING; startedAt = android.os.SystemClock.elapsedRealtime()
        val sink = AudioTrackSink { data, bits, rate, channels, frames, stamp ->
            for (observer in decodedObservers) observer.onData(data.asReadOnlyBuffer(), bits, rate, channels, frames, stamp)
        }
        lateinit var next: LivePeer
        next = LivePeer(context, connection, room.getString("whep_url"), null, false, { phase -> main.post {
            if (current() && peer === next) {
                when (phase) {
                    PeerConnection.PeerConnectionState.CONNECTED -> {
                        reconnect.transportConnected()
                        state = Player.STATE_READY
                        // A transport can connect and deliver only a short burst. Keep
                        // the retry budget until media actually flows for a stable window.
                        if (!requested || suppressed) reconnect.connected()
                        receivedPackets = 0L
                        mediaHealth.reset(android.os.SystemClock.elapsedRealtime())
                        main.removeCallbacks(mediaProbe); main.postDelayed(mediaProbe, 1000)
                    }
                    PeerConnection.PeerConnectionState.DISCONNECTED, PeerConnection.PeerConnectionState.FAILED -> {
                        main.removeCallbacks(mediaProbe)
                        state = Player.STATE_BUFFERING; reconnect.lost()
                    }
                    else -> Unit
                }
                gain(); changed(snapshot()); invalidateState()
            }
        } }, sink, playDecodedAudio = true)
        next.setVolume(0.0); peer = next
        worker.execute {
            try {
                val origin = room.optString("api_url").ifBlank { room.optString("socket_url") }
                require(origin.isNotBlank()) { "LIVE_COMMUNITY_ORIGIN" }
                check(current() && peer === next)
                val roomSocket = NativeCommunitySocket(origin, mapOf("session_id" to room.getString("id"),
                    "guest_id" to java.util.UUID.randomUUID().toString().replace("-", ""),
                    "guest_name" to room.optString("guest_name", "Listener").take(32)), main, { current() && peer === next }, ::socketEvent)
                socketPeer = next; socket = roomSocket
                check(current() && peer === next)
                roomSocket.connect()
                roomSocket.awaitConnected()
                check(current() && peer === next) { "STALE_LIVE_LISTENER" }
                next.start()
            }
            catch (error: Exception) { main.post { if (current() && peer === next) {
                state = Player.STATE_BUFFERING; reconnect.lost(); changed(snapshot()); invalidateState()
            } } }
        }
        invalidateState(); return Futures.immediateVoidFuture()
    }
    override fun handleSetPlayWhenReady(playWhenReady: Boolean): ListenableFuture<*> {
        if (playWhenReady && state == Player.STATE_IDLE && (peer == null || failure != null)) handlePrepare()
        setRequested(playWhenReady, Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST); return Futures.immediateVoidFuture()
    }
    override fun handleSetVolume(volume: Float): ListenableFuture<*> { volumeValue = volume; gain(); changed(snapshot()); invalidateState(); return Futures.immediateVoidFuture() }
    private fun stopOutput() {
        main.removeCallbacks(mediaProbe)
        reconnect.cancel()
        main.removeCallbacks(leaseExpired)
        ++artworkRevision; artworkUrl = null; artWorker.queue.clear()
        setRequested(false, Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST)
        state = Player.STATE_IDLE
        val previous = peer; peer = null
        previous?.cancel()
        val previousSocket = socket; socket = null
        previousSocket?.cancel()
        if (previous != null || previousSocket != null) worker.execute {
            previousSocket?.close()
            if (socketPeer === previous) { socket?.close(); socket = null; socketPeer = null }
            previous?.close()
        }
        changed(snapshot()); invalidateState()
    }
    override fun handleStop(): ListenableFuture<*> { stopOutput(); return Futures.immediateVoidFuture() }
    override fun handleRelease(): ListenableFuture<*> {
        stopOutput(); closed = true
        changed(JSONObject().put("generation", epoch).put("session", JSONObject.NULL).put("connected", false).put("messages", JSONArray()).put("program", JSONObject.NULL))
        connection.resetListeners.remove(reset); focus.close(); main.removeCallbacksAndMessages(null); worker.shutdown()
        artWorker.shutdownNow()
        java.util.concurrent.CompletableFuture.runAsync { publicArtwork.close() }
        return Futures.immediateVoidFuture()
    }
    companion object {
        /** In-process decoded-audio diagnostics only; no JS, IPC or programme recapture. */
        internal val decodedObservers = CopyOnWriteArraySet<AudioTrackSink>()
    }
}
