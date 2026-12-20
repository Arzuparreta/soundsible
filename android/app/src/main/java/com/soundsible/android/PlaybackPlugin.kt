package com.soundsible.android

import android.content.ComponentName
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import androidx.media3.common.*
import androidx.media3.common.util.UnstableApi
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.getcapacitor.*
import com.getcapacitor.annotation.CapacitorPlugin
import com.google.common.util.concurrent.ListenableFuture

@UnstableApi
@CapacitorPlugin(name = "SoundsiblePlayback")
class PlaybackPlugin : Plugin() {
    private val liveRequests = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
    private val liveWorker = java.util.concurrent.ThreadPoolExecutor(1, 1, 0, java.util.concurrent.TimeUnit.MILLISECONDS, java.util.concurrent.ArrayBlockingQueue<Runnable>(2))
    private var sequence = 0L
    private var alive = true
    private var visible = true
    private var controller: MediaController? = null
    private var pending: ListenableFuture<MediaController>? = null
    private val main = Handler(Looper.getMainLooper())
    private data class CachedQueueSnapshot(
        val revision: Long,
        val generation: Long,
        val timeline: Timeline?,
        val queue: JSArray,
        val items: JSArray,
        val queueToken: String,
        val programToken: String,
    )
    private var queueSnapshotCache: CachedQueueSnapshot? = null
    private var queueDirty = true
    private var queueRevision = 0L
    private var lastPublishedQueueRevision = -1L
    private var lastPublishedEpoch = -1L
    private val listener = object : Player.Listener {
        override fun onEvents(player: Player, events: Player.Events) {
            if (events.containsAny(
                    Player.EVENT_TIMELINE_CHANGED,
                    Player.EVENT_MEDIA_METADATA_CHANGED,
                    Player.EVENT_PLAYLIST_METADATA_CHANGED,
                    Player.EVENT_MEDIA_ITEM_TRANSITION,
                    Player.EVENT_POSITION_DISCONTINUITY,
                )
            ) {
                queueDirty = true
            }
            publish()
            syncTicker()
        }
    }
    private val deviceEvents: (String, org.json.JSONObject) -> Unit = { event, payload ->
        val forwarded = runCatching { JSObject.fromJSONObject(payload) }.getOrNull()
        if (alive && forwarded != null) bridge.execute { notifyListeners(event, forwarded) }
    }
    private fun shouldTick(p: MediaController?): Boolean =
        p != null && (p.isPlaying || p.playbackState == Player.STATE_BUFFERING || (p.playbackState == Player.STATE_READY && p.playWhenReady))
    private fun syncTicker() {
        main.removeCallbacks(ticker)
        if (alive && visible && shouldTick(controller)) main.postDelayed(ticker, 500)
    }
    private val ticker = object : Runnable {
        override fun run() {
            if (!alive || !visible) return
            if (shouldTick(controller)) {
                publish(includeSessionState = false)
                main.postDelayed(this, 500)
            }
        }
    }
    private val connection get() = EngineConnection.shared(context)
    private fun generation() = connection.generation

    override fun load() {
        lastPublishedQueueRevision = -1L
        lastPublishedEpoch = -1L
        NativeDeviceEvents.listeners.add(deviceEvents)
        pending = MediaController.Builder(context, SessionToken(context, ComponentName(context, PlaybackService::class.java))).setListener(object : MediaController.Listener { override fun onExtrasChanged(controller: MediaController, extras: Bundle) { publish() } }).buildAsync().also { future ->
            future.addListener({ try { if (alive) { controller = future.get(); controller?.addListener(listener); publish(forceFullQueue = true); syncTicker() } } catch (_: Exception) {} }, java.util.concurrent.Executor { task -> main.post(task) })
        }
    }
    private fun queueSnapshot(p: MediaController?, epoch: Long): CachedQueueSnapshot {
        if (p == null) {
            val existing = queueSnapshotCache
            if (existing != null && existing.generation == epoch && existing.timeline == null && existing.queue.length() == 0) {
                return existing
            }
            return CachedQueueSnapshot(++queueRevision, epoch, null, JSArray(), JSArray(), "", "").also { queueSnapshotCache = it }
        }
        val timeline = p.currentTimeline
        val cached = queueSnapshotCache
        if (!queueDirty && cached != null && cached.generation == epoch && cached.timeline === timeline && cached.queue.length() == p.mediaItemCount) {
            return cached
        }
        val queue = JSArray()
        val items = JSArray()
        for (i in 0 until p.mediaItemCount) {
            val item = p.getMediaItemAt(i)
            queue.put(item.mediaId)
            items.put(JSObject().put("item_id", item.mediaMetadata.extras?.getString(ProgramQueue.ITEM)).put("lane", item.mediaMetadata.extras?.getString(ProgramQueue.LANE)).put("pendingResolve", item.mediaMetadata.extras?.getString(ProgramQueue.PENDING)?.let { JSObject(it) }).put("routeOwnerKey", item.mediaMetadata.extras?.getString(ProgramQueue.BRIDGE_OWNER)).put("generated", (item.mediaMetadata.extras?.getBoolean("radioGenerated") == true || item.mediaMetadata.extras?.getBoolean("autoplayGenerated") == true)).put("generatedSource", if (item.mediaMetadata.extras?.getBoolean("autoplayGenerated") == true) "autoplay" else if (item.mediaMetadata.extras?.getBoolean("radioGenerated") == true) "radio" else null).put("offline", item.mediaMetadata.extras?.getBoolean("offline") ?: false).put("mediaKind", if (item.mediaMetadata.extras?.getBoolean(ProgramQueue.PODCAST) == true) "podcast_episode" else null).put("source", item.mediaMetadata.extras?.getString(ProgramQueue.SOURCE)).put("cover", item.mediaMetadata.extras?.getString(ProgramQueue.COVER)).put("key", ProgramQueue.key(p, i)).put("id", item.mediaId).put("title", item.mediaMetadata.title?.toString() ?: "").put("artist", item.mediaMetadata.artist?.toString() ?: "").put("album", item.mediaMetadata.albumTitle?.toString() ?: "")
                .put("album_artist", item.mediaMetadata.albumArtist?.toString()).put("track_number", item.mediaMetadata.trackNumber)
                .put("disc_number", item.mediaMetadata.discNumber).put("year", item.mediaMetadata.releaseYear))
        }
        queueDirty = false
        return CachedQueueSnapshot(++queueRevision, epoch, timeline, queue, items, ProgramQueue.token(p), ProgramQueue.programToken(p)).also { queueSnapshotCache = it }
    }
    private fun snapshot(includeFullQueue: Boolean = true): JSObject {
        val p = controller
        val hasItems = p != null && p.mediaItemCount > 0
        val currentIndex = if (hasItems) p!!.currentMediaItemIndex else -1
        val epoch = generation()
        val qs = queueSnapshot(p, epoch)
        val queueChanged = qs.revision != lastPublishedQueueRevision || epoch != lastPublishedEpoch
        val emitQueue = includeFullQueue || queueChanged
        if (emitQueue) {
            lastPublishedQueueRevision = qs.revision
            lastPublishedEpoch = epoch
        }
        val activeItemMeta = if (hasItems && currentIndex in 0 until p!!.mediaItemCount) {
            p.getMediaItemAt(currentIndex).mediaMetadata
        } else null
        val title = activeItemMeta?.title?.toString()?.takeIf { it.isNotEmpty() }
            ?: (if (hasItems) p!!.mediaMetadata.title?.toString() ?: "" else "")
        val artist = activeItemMeta?.artist?.toString()?.takeIf { it.isNotEmpty() }
            ?: (if (hasItems) p!!.mediaMetadata.artist?.toString() ?: "" else "")
        val extras = p?.sessionExtras?.takeIf { connection.station }
        val preview = if (hasItems && extras?.getString("previewKey") == ProgramQueue.key(p!!, p.currentMediaItemIndex) && extras.getLong("previewGeneration") == generation()) {
            JSObject().put("key", extras.getString("previewKey"))
                .put("preparation", extras.getString("previewPreparation")?.let { JSObject(it) })
                .put("retryAttempt", extras.getInt("previewRetryAttempt"))
                .put("retryPending", extras.getBoolean("previewRetryPending"))
                .put("retryNotBeforeMs", extras.getLong("previewRetryNotBefore"))
        } else null
        val radioError = if (extras?.getLong("radioGeneration", -1L) == generation()) extras.getInt("radioErrorStatus") else 0
        val autoplayError = if (extras?.getLong("autoplayGeneration", -1L) == generation()) extras.getInt("autoplayErrorStatus") else 0
        val djError = if (extras?.getLong("djGeneration", -1L) == generation()) extras.getInt("djErrorStatus") else 0
        val plannerError = if (djError != 0) djError else if (radioError != 0) radioError else autoplayError
        val authFailure = (preview != null && extras?.getBoolean("previewAuthFailure") == true) || plannerError == 401
        val radio = if (extras?.getLong("radioGeneration", -1L) == generation()) JSObject().put("active", extras.getBoolean("radioActive")).put("phase", extras.getString("radioPhase")).put("profile", extras.getString("radioProfile")) else null
        val autoplay = if (extras?.getLong("autoplayGeneration", -1L) == generation()) JSObject().put("enabled", if (extras.getBoolean("autoplayKnown")) extras.getBoolean("autoplayEnabled") else null).put("settingsPhase", extras.getString("autoplaySettingsPhase")).put("active", extras.getBoolean("autoplayActive")).put("phase", extras.getString("autoplayPhase")) else null
        val continuation = if (radio?.optBoolean("active") == true) {
            extras?.getString("radioSeed")?.let {
                MusicContinuation.Fixed(JSObject(it), radio.optString("profile", "balanced"))
            }
        } else if (autoplay != null) {
            MusicContinuation.QueueChoice.read(extras?.getString("continuationChoice"))
        } else null
        val leveling = if (extras?.getLong("levelingGeneration", -1L) == generation()) JSObject().put("enabled", if (extras.getBoolean("levelingKnown")) extras.getBoolean("levelingEnabled") else null).put("settingsPhase", extras.getString("levelingSettingsPhase")) else null
        val mixing = if (extras?.getLong("mixingGeneration", -1L) == generation()) JSObject().put("enabled", if (extras.getBoolean("mixingKnown")) extras.getBoolean("mixingEnabled") else null).put("settingsPhase", extras.getString("mixingSettingsPhase")) else null
        val dj = if (extras?.getLong("djGeneration", -1L) == generation()) JSObject().put("active", extras.getBoolean("djActive")).put("phase", extras.getString("djPhase")).put("editRevision", extras.getLong("djEditRevision")).put("editableFrom", extras.getInt("djEditableFrom")).put("protectedKeys", extras.getString("djProtectedKeys")?.let { JSArray(it) }).put("editOutcome", extras.getString("djEditOutcome")).put("requestTitle", extras.getString("djRequestTitle")).put("sources", extras.getString("djSources")?.let { JSArray(it) }) else null
        val result = JSObject().put("dj", dj).put("leveling", leveling).put("mixing", mixing).put("autoplay", autoplay).put("radio", radio).put("continuation", continuation?.toWire()?.let { JSObject(it.toString()) }).put("preview", preview).put("sequence", ++sequence).put("generation", epoch)
            .put("queueToken", qs.queueToken).put("programToken", qs.programToken).put("queueRevision", qs.revision)
            .put("ready", ready(p)).put("playing", p?.isPlaying ?: false)
            .put("volume", p?.takeIf { it.isCommandAvailable(Player.COMMAND_GET_VOLUME) && it.isCommandAvailable(Player.COMMAND_SET_VOLUME) }?.volume)
            .put("playWhenReady", p?.playWhenReady ?: false).put("errorKind", if (authFailure) "auth" else if (plannerError == 403) "permission" else PlaybackRecovery.kind(p?.playerError))
            .put("shuffle", p?.shuffleModeEnabled ?: false).put("repeat", p?.repeatMode ?: Player.REPEAT_MODE_OFF)
            .put("hasNext", p?.hasNextMediaItem() ?: false).put("hasPrevious", p?.hasPreviousMediaItem() ?: false)
            .put("state", p?.playbackState ?: Player.STATE_IDLE).put("index", currentIndex)
            .put("id", p?.currentMediaItem?.mediaId ?: "")
            .put("title", title).put("artist", artist)
            .put("seekable", hasItems && p!!.isCurrentMediaItemSeekable).put("positionMs", if (hasItems) p!!.currentPosition else 0).put("durationMs", if (hasItems) p!!.duration.coerceAtLeast(0) else 0)
            .put("error", p?.playerError?.errorCode ?: 0)
            .put("errorStatus", if (authFailure) 401 else if (plannerError == 403) 403 else generateSequence(p?.playerError as Throwable?) { it.cause }.filterIsInstance<androidx.media3.datasource.HttpDataSource.InvalidResponseCodeException>().firstOrNull()?.responseCode ?: 0)
        if (emitQueue) {
            result.put("items", qs.items).put("queue", qs.queue)
        }
        return result
    }
    private fun ready(p: MediaController?): Boolean = p != null &&
        (connection.station || p.sessionExtras.getLong(DeviceProgram.READY_GENERATION, -1) == generation())

    private fun liveSnapshot(): JSObject {
        val generation = EngineConnection.shared(context).generation
        fun scoped(key: String): JSObject? = controller?.sessionExtras?.getString(key)?.let { value ->
            runCatching { JSObject(value).takeIf { it.optLong("generation", -1) == generation } }.getOrNull()
        }
        return JSObject().put("generation", generation).put("ready", controller != null)
            .put("host", scoped("nativeLiveHost")).put("listener", scoped("nativeLiveListener"))
    }
    private fun deviceSnapshot(): JSObject {
        val generation = EngineConnection.shared(context).generation
        val state = controller?.sessionExtras?.getString("nativeDevice")?.let {
            runCatching { JSObject(it).takeIf { value -> value.optLong("generation", -1) == generation } }.getOrNull()
        }
        return state ?: JSObject().put("generation", generation).put("device_id", org.json.JSONObject.NULL).put("connected", false)
    }
    private fun rejectConnectedOnly(call: PluginCall): Boolean {
        if (connection.station) return false
        call.reject("Requires the station library", "UNAVAILABLE")
        return true
    }

    @PluginMethod fun deviceState(call: PluginCall) {
        if (rejectConnectedOnly(call)) return
        main.post { call.resolve(deviceSnapshot()) }
    }
    /** Watch another device on the service's account socket for connected mode; `device_id: null` stops. */
    @PluginMethod fun deviceWatch(call: PluginCall) {
        if (rejectConnectedOnly(call)) return
        main.post {
            val connection = EngineConnection.shared(context)
            val generation = call.getInt("generation")?.toLong() ?: -1L
            val session = NativeDeviceEvents.session
            if (!alive || generation != connection.generation || session == null) { call.reject("Device watch unavailable", "DEVICE_WATCH"); return@post }
            val id = if (call.data.isNull("device_id")) null else call.getString("device_id")
            session.watch(id) { ack ->
                val answer = ack?.let { runCatching { JSObject.fromJSONObject(it) }.getOrNull() }
                if (answer != null && alive && generation == connection.generation) call.resolve(answer) else call.reject("Device watch failed", "DEVICE_WATCH")
            }
        }
    }
    @PluginMethod fun deviceRename(call: PluginCall) {
        if (rejectConnectedOnly(call)) return
        main.post {
            try {
                val connection = EngineConnection.shared(context)
                val generation = call.getInt("generation")?.toLong() ?: -1L
                require(generation == connection.generation)
                val active = controller ?: error("NOT_READY")
                val future = active.sendCustomCommand(ProgramQueue.command, Bundle().apply {
                    putString("action", "deviceRename"); putLong("generation", generation); putString("name", call.getString("name") ?: error("NO_NAME"))
                })
                future.addListener({
                    try { require(alive && generation == connection.generation && future.get().resultCode == androidx.media3.session.SessionResult.RESULT_SUCCESS); call.resolve(deviceSnapshot()) }
                    catch (_: Exception) { call.reject("Device name rejected or session changed", "DEVICE_RENAME") }
                }, { task -> main.post(task) })
            } catch (_: Exception) { call.reject("Device rename unavailable", "DEVICE_RENAME") }
        }
    }
    // Snapshots read the MediaController, which belongs to the main thread.
    // Capacitor adds and removes listeners on its own thread and copies the
    // unsynchronised list when notifying, so notifying from here could copy a
    // half-updated list holding null and crash the app; notify on its thread.
    private fun publish(includeSessionState: Boolean = true, forceFullQueue: Boolean = false) {
        if (!alive || !visible) return
        val playback = snapshot(includeFullQueue = forceFullQueue)
        if (!connection.station || !includeSessionState) {
            bridge.execute { notifyListeners("playbackState", playback) }
            return
        }
        val live = liveSnapshot(); val device = deviceSnapshot()
        bridge.execute { notifyListeners("playbackState", playback); notifyListeners("nativeLiveState", live); notifyListeners("nativeDeviceState", device) }
    }
    @PluginMethod fun liveDirectory(call: PluginCall) {
        if (rejectConnectedOnly(call)) return
        val connection = EngineConnection.shared(context)
        val generation = call.getInt("generation")?.toLong() ?: -1L
        val id = "live-directory-${java.util.UUID.randomUUID()}"
        liveRequests.add(id)
        try { liveWorker.execute {
            try {
                require(alive && generation == connection.generation)
                val result = NativeLiveDirectory.load(connection, generation, id)
                main.post { if (alive && generation == connection.generation) call.resolve(result) else call.reject("Live session changed", "LIVE_DIRECTORY") }
            } catch (_: NativeLiveAuthenticationExpired) { main.post { call.reject("Authentication expired", "AUTH_EXPIRED") } }
            catch (_: Exception) { main.post { call.reject("Live directory unavailable", "LIVE_DIRECTORY") } }
            finally { liveRequests.remove(id) }
        } } catch (_: java.util.concurrent.RejectedExecutionException) { liveRequests.remove(id); call.reject("Live directory busy", "LIVE_DIRECTORY") }
    }
    @PluginMethod fun liveState(call: PluginCall) {
        if (rejectConnectedOnly(call)) return
        main.post { call.resolve(liveSnapshot()) }
    }
    @PluginMethod fun liveCommand(call: PluginCall) {
        if (rejectConnectedOnly(call)) return
        main.post {
            try {
                val connection = EngineConnection.shared(context)
                val generation = call.getInt("generation")?.toLong() ?: -1L
                require(generation == connection.generation)
                val active = controller ?: error("NOT_READY")
                val action = call.getString("action") ?: error("NO_ACTION")
                require(action in listOf("liveStart", "liveStop", "liveTitle", "liveChat", "liveListen", "liveLeave", "livePause", "liveResume", "liveVolume"))
                val args = Bundle().apply {
                    putLong("generation", generation); putString("action", action)
                    putString("title", call.getString("title")); putString("text", call.getString("text")); putFloat("volume", (call.getDouble("volume") ?: -1.0).toFloat())
                    call.getObject("session")?.toString()?.let { require(it.length <= 65536); putString("session", it) }
                }
                val future = active.sendCustomCommand(ProgramQueue.command, args)
                future.addListener({
                    try {
                        val result = future.get()
                        if (result.resultCode == androidx.media3.session.SessionError.ERROR_SESSION_AUTHENTICATION_EXPIRED) call.reject("Authentication expired", "AUTH_EXPIRED")
                        else {
                            require(alive && generation == connection.generation && result.resultCode == androidx.media3.session.SessionResult.RESULT_SUCCESS)
                            call.resolve(liveSnapshot())
                        }
                    } catch (_: Exception) { call.reject("Live command unavailable or session changed", "LIVE_COMMAND") }
                }, { task -> main.post(task) })
            } catch (_: Exception) { call.reject("Live unavailable or session changed", "LIVE_COMMAND") }
        }
    }
    override fun handleOnPause() { visible = false; main.removeCallbacks(ticker) }
    override fun handleOnResume() { visible = true; publish(forceFullQueue = true); syncTicker() }
    @PluginMethod fun state(call: PluginCall) { main.post { call.resolve(snapshot(includeFullQueue = true)) } }
    @PluginMethod fun command(call: PluginCall) { main.post {
        try {
            require((call.getInt("generation")?.toLong() ?: -1L) == generation())
            val p = controller?.takeIf(::ready) ?: error("NOT_READY")
            when (call.getString("action")) {
                "djSelection", "djContext", "djRequest", "djRepair", "djSettings", "dj", "djStop", "queue", "play", "select", "move", "remove", "append", "insertAfter", "clearManual", "clearContext", "retry", "stop", "skip", "radio", "autoplay", "continuation", "leveling", "mixing", "metadata", "retireSource" -> {
                    val queue = call.getString("action") == "queue"
                    val shuffle = call.getBoolean("shuffle") ?: false
                    val opening = if (queue) ProgramQueueWindow.split(
                        call.getArray("tracks") ?: error("NO_TRACKS"), call.getInt("index") ?: 0, shuffle
                    ) else null
                    val replacement = if (opening != null) java.util.UUID.randomUUID().toString() else null
                    val args = Bundle().apply {
                        if (call.getString("action") == "metadata") putString("metadataRevision", java.util.UUID.randomUUID().toString())
                        putBoolean("resetRequestGroups", call.getBoolean("resetRequestGroups") ?: false)
                        putBoolean("fromCurrent", call.getBoolean("fromCurrent") ?: true)
                        putString("label", call.getString("label"))
                        putString("sources", call.getArray("sources")?.toString())
                        putBoolean("shuffle", shuffle)
                        putBoolean("similar", call.getBoolean("similar") ?: false)
                        putString("replacement", replacement)
                        putBoolean("reload", call.getBoolean("reload") ?: false); putBoolean("enabled", call.getBoolean("enabled") ?: false); putString("profile", call.getString("profile"))
                        putInt("seconds", call.getInt("seconds") ?: 0)
                        putLong("generation", generation())
                        putString("programToken", call.getString("programToken"))
                        putString("continuationKind", call.getString("kind"))
                        putString("queueId", call.getString("queueId"))
                        putString("beforeKey", call.getString("beforeKey"))
                        putString("id", call.getString("id"))
                        putString("action", call.getString("action")); putString("queueToken", if (call.getString("action") in listOf("play", "queue")) ProgramQueue.token(p) else call.getString("queueToken")); putString("key", if (call.getString("action") == "play" && p.mediaItemCount > 0) ProgramQueue.key(p, p.currentMediaItemIndex) else call.getString("key"))
                        putString("tracks", opening?.rows ?: call.getArray("tracks")?.toString())
                        call.getDouble("positionMs")?.let { putLong("positionMs", it.toLong().coerceAtLeast(0)) }
                        putString("contextKind", call.getObject("context")?.getString("kind")); putString("contextId", call.getObject("context")?.getString("id"))
                        putInt("index", if (call.getString("action") == "play") p.currentMediaItemIndex else opening?.index ?: call.getInt("index") ?: -1); putInt("toIndex", call.getInt("toIndex") ?: -1)
                    }
                    if (replacement != null && opening != null && opening.remaining.isNotEmpty()) {
                        ProgramQueueWindow.staged[replacement] = opening.remaining
                        main.postDelayed({ ProgramQueueWindow.staged.remove(replacement) }, 5000)
                    }
                    val result = p.sendCustomCommand(ProgramQueue.command, args)
                    result.addListener({
                        if (replacement != null) ProgramQueueWindow.staged.remove(replacement)
                        try {
                            require(alive && args.getLong("generation") == generation() && result.get().resultCode == androidx.media3.session.SessionResult.RESULT_SUCCESS)
                            if (args.getString("action") == "stop") awaitClosed(call, p, args.getLong("generation"), android.os.SystemClock.elapsedRealtime() + 3000)
                            else if (args.getString("action") == "retireSource") awaitRetired(call, p, args, android.os.SystemClock.elapsedRealtime() + 3000)
                            else if (args.getString("action") == "metadata") awaitMetadata(call, p, args, android.os.SystemClock.elapsedRealtime() + 3000)
                            else if (args.getString("action") == "queue") awaitQueue(call, p, args, android.os.SystemClock.elapsedRealtime() + 3000)
                            else if (args.getString("action") in listOf("dj", "djSelection", "djStop")) awaitDj(call, p, args, android.os.SystemClock.elapsedRealtime() + 3000)
                            else call.resolve(snapshot())
                        } catch (_: Exception) { call.reject("Queue changed or session unavailable", "PLAYBACK_COMMAND") }
                    }, java.util.concurrent.Executor { task -> main.post(task) })
                    return@post
                }
                "pause" -> p.pause()
                "seek" -> p.seekTo((call.getDouble("positionMs") ?: 0.0).toLong().coerceAtLeast(0))
                "volume" -> {
                    require(p.isCommandAvailable(Player.COMMAND_SET_VOLUME))
                    val level = call.getDouble("level") ?: error("NO_VOLUME_LEVEL")
                    require(level in 0.0..1.0)
                    p.volume = level.toFloat()
                }
                "shuffle" -> {
                    require(p.isCommandAvailable(Player.COMMAND_SET_SHUFFLE_MODE))
                    p.shuffleModeEnabled = call.getBoolean("enabled") ?: error("NO_SHUFFLE_MODE")
                }
                "repeat" -> {
                    require(p.isCommandAvailable(Player.COMMAND_SET_REPEAT_MODE))
                    val mode = call.getInt("mode") ?: error("NO_REPEAT_MODE")
                    require(mode in Player.REPEAT_MODE_OFF..Player.REPEAT_MODE_ALL)
                    p.repeatMode = mode
                }
                "next" -> p.seekToNextMediaItem()
                "previous" -> p.seekToPreviousMediaItem()
                else -> error("INVALID_COMMAND")
            }
            call.resolve(snapshot())
        } catch (_: Exception) { call.reject("Playback unavailable or session changed", "PLAYBACK_COMMAND") }
    } }
    private fun awaitMetadata(call: PluginCall, player: androidx.media3.session.MediaController, args: Bundle, deadline: Long) {
        if (!alive || generation() != args.getLong("generation")) { call.reject("Account changed", "PLAYBACK_COMMAND"); return }
        val rows = org.json.JSONArray(args.getString("tracks"))
        val updates = (0 until rows.length()).map { rows.getJSONObject(it) }.associateBy { it.getString("id") }
        val observed = (0 until player.mediaItemCount).all { index ->
            val item = player.getMediaItemAt(index); val row = updates[item.mediaId]
            row == null || item.mediaMetadata.extras?.getString(ProgramQueue.SOURCE) != "local" ||
                (item.mediaMetadata.extras?.getString("metadataRevision") == args.getString("metadataRevision") && item.mediaMetadata.title?.toString() == row.getString("title") && item.mediaMetadata.artist?.toString() == row.getString("artist") && item.mediaMetadata.albumTitle?.toString() == row.getString("album"))
        }
        if (observed) call.resolve(snapshot())
        else if (android.os.SystemClock.elapsedRealtime() >= deadline) call.reject("Metadata not observed", "PLAYBACK_COMMAND")
        else main.postDelayed({ awaitMetadata(call, player, args, deadline) }, 25)
    }
    private fun awaitRetired(call: PluginCall, player: MediaController, args: Bundle, deadline: Long) {
        if (!alive || controller !== player || generation() != args.getLong("generation")) { call.reject("Session changed", "PLAYBACK_COMMAND"); return }
        if (player.mediaItemCount == 0) { awaitClosed(call, player, args.getLong("generation"), deadline); return }
        val present = (0 until player.mediaItemCount).any { index ->
            val item = player.getMediaItemAt(index)
            item.mediaId == args.getString("id") && item.mediaMetadata.extras?.getString(ProgramQueue.SOURCE) == "local"
        }
        if (!present) call.resolve(snapshot())
        else if (android.os.SystemClock.elapsedRealtime() >= deadline) call.reject("Source retirement was not observed", "PLAYBACK_COMMAND")
        else main.postDelayed({ awaitRetired(call, player, args, deadline) }, 20)
    }
    private fun awaitQueue(call: PluginCall, player: MediaController, args: Bundle, deadline: Long) {
        if (!alive || controller !== player || generation() != args.getLong("generation")) { call.reject("Session changed", "PLAYBACK_COMMAND"); return }
        val rows = org.json.JSONArray(args.getString("tracks"))
        val selected = rows.getJSONObject(args.getInt("index"))
        val djSelection = player.sessionExtras.getBoolean("djActive") && player.currentMediaItem?.mediaId == selected.getString("id")
        if (ProgramQueue.token(player) != args.getString("queueToken") && djSelection) { call.resolve(snapshot()); return }
        if (ProgramQueue.programToken(player) == args.getString("replacement")) { call.resolve(snapshot()); return }
        if (android.os.SystemClock.elapsedRealtime() >= deadline) { call.reject("Queue replacement was not observed", "PLAYBACK_COMMAND"); return }
        main.postDelayed({ awaitQueue(call, player, args, deadline) }, 20)
    }
    private fun awaitDj(call: PluginCall, player: MediaController, args: Bundle, deadline: Long) {
        if (!alive || controller !== player || generation() != args.getLong("generation")) { call.reject("Session changed", "PLAYBACK_COMMAND"); return }
        val expected = args.getString("action") != "djStop"
        if (player.sessionExtras.getLong("djGeneration", -1L) == args.getLong("generation") &&
            player.sessionExtras.getBoolean("djActive") == expected) {
            call.resolve(snapshot()); return
        }
        if (android.os.SystemClock.elapsedRealtime() >= deadline) { call.reject("DJ mode change was not observed", "PLAYBACK_COMMAND"); return }
        main.postDelayed({ awaitDj(call, player, args, deadline) }, 20)
    }
    /** Custom-command result acknowledges service mutation; observe its IPC state before resolving. */
    private fun awaitClosed(call: PluginCall, player: MediaController, epoch: Long, deadline: Long) {
        if (!alive || controller !== player || generation() != epoch) { call.reject("Session changed", "PLAYBACK_COMMAND"); return }
        if (player.mediaItemCount == 0 && !player.playWhenReady && !player.shuffleModeEnabled && player.repeatMode == Player.REPEAT_MODE_OFF && player.playbackState == Player.STATE_IDLE && player.playerError == null) {
            call.resolve(snapshot()); return
        }
        if (android.os.SystemClock.elapsedRealtime() >= deadline) { call.reject("Program closure was not observed", "PLAYBACK_COMMAND"); return }
        main.postDelayed({ awaitClosed(call, player, epoch, deadline) }, 20)
    }
    override fun handleOnDestroy() {
        NativeDeviceEvents.listeners.remove(deviceEvents)
        alive = false; liveRequests.forEach { EngineConnection.shared(context).cancel(it) }; liveRequests.clear(); liveWorker.shutdownNow(); main.removeCallbacksAndMessages(null); controller?.removeListener(listener)
        pending?.let { MediaController.releaseFuture(it) }; controller = null
    }
}
