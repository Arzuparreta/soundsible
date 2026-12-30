package com.soundsible.android

import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.media3.common.*
import androidx.media3.common.audio.ChannelMixingAudioProcessor
import androidx.media3.common.audio.ChannelMixingMatrix
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.DefaultAudioSink
import androidx.media3.exoplayer.source.MediaSource
import java.nio.ByteBuffer

/** Executes an occurrence route on the native output clock, independent of the WebView. */
@UnstableApi
internal class ProgramDjSession(private val context: Context, private val generation: Long,
    private val ownsAccount: () -> Boolean, private val sources: MediaSource.Factory,
    private val tap: ProgramPcmTap, private val leveling: () -> Boolean,
    initial: List<Row>, startPositionMs: Long = 0, private val mixing: () -> Boolean = { true },
    private val refine: (ProgramDjSession) -> Unit = {}, private val changed: () -> Unit = {}, startIndex: Int = 0, initialHeard: Set<String> = emptySet()) : AutoCloseable {
    companion object {
        const val CONTEXT_LEAD = "soundsible_dj_context_lead"
        /** Playout the outgoing deck holds its final speed before the blend is armed on it. */
        const val RAMP_SETTLE_US = 1000000L
        // Outgoing media seconds of a ramp when the plan sends none (the
        // deck is still returning from the last blend): shared/main/dj/timing.py.
        private const val DEFAULT_RAMP_LEAD_US = 15000000L
        private const val DEFAULT_RAMP_US = 8000000L
    }
    /** The outgoing deck's way to the plan's speed; `fromSpeed` is captured when it begins. */
    private class Ramp(var fromSpeed: Float? = null, var startUs: Long, val endUs: Long, var settledAtUs: Long? = null)
    private var ramp: Ramp? = null
    data class Row(val item: MediaItem, val proposal: ProgramDjPlan.Proposal? = null, val kind: String = "user") {
        val ownerKey: String? get() = item.mediaMetadata.extras?.getString(ProgramQueue.BRIDGE_OWNER)
    }
    data class RouteSnapshot(val epoch: Long, val revision: Long, val floor: Int, val rows: List<Row>)
    data class LiveDeck(val item: MediaItem, val positionMs: Long, val durationMs: Long, val gain: Double)
    data class LiveSnapshot(val primary: LiveDeck?, val secondary: LiveDeck?, val mix: ProgramMixOutput.LiveView)
    fun liveSnapshot(): LiveSnapshot? {
        check(Looper.myLooper() == main.looper)
        if (!owns()) return null
        val mix = output.liveView()
        fun deck(slot: Int): LiveDeck? = route.getOrNull(indices[slot])?.let {
            LiveDeck(it.item, decks[slot].currentPosition, decks[slot].duration.coerceAtLeast(0), mix.gains[slot])
        }
        return LiveSnapshot(deck(mix.primary), mix.secondary?.let(::deck), mix)
    }
    fun transitionState(): org.json.JSONObject {
        check(Looper.myLooper() == main.looper)
        val view = output.liveView()
        val window = output.transition()
        val status = when {
            view.phase == "crossfading" -> "mixing"
            armed && window != null -> "armed"
            else -> "idle"
        }
        return org.json.JSONObject().put("status", status).apply {
            if (status != "idle" && window != null) {
                route.getOrNull(indices[window.incoming])?.item?.mediaMetadata?.extras?.getString(ProgramQueue.KEY)
                    ?.takeIf { it.isNotBlank() }?.let { put("next_queue_id", it) }
                plan?.outCueUs?.let { us ->
                    val sec = us / 1_000_000.0
                    if (sec.isFinite() && sec >= 0.0) put("at", sec)
                }
            }
        }
    }
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var closed = false
    private var route = initial.toList()
    private var contextLead = initial.drop(1).firstOrNull { it.item.mediaMetadata.extras?.getBoolean(CONTEXT_LEAD) == true }?.item?.mediaMetadata?.extras?.getString(ProgramQueue.KEY)
    private var routeRevision = 0L
    private val heard = linkedSetOf<String>().apply { addAll(initialHeard.take(80)) }
    private val indices = intArrayOf(startIndex, -1)
    private var current = startIndex
    private var armed = false
    private var recovering = false
    private val retryProgress = ProgramDjRetryProgress()
    private var pendingSince = 0L
    private var plan: ProgramDjPlan.Plan? = null
    @Volatile private var streams = arrayOfNulls<ProgramPcmTap.Stream>(2)
    private fun owns() = !closed && ownsAccount()
    /** Whether this session may still be read for a state publication: an account change leaves it set until it is closed. */
    fun readable(): Boolean = owns()
    private val output: ProgramMixOutput = ProgramMixOutput(context, ::owns, { bytes, rate, channels, frame ->
        streams[outputSlot(frame)]?.let { stream -> tap.offer(ByteBuffer.wrap(bytes), rate, channels, stream, frame) }
    }, hasObserver = tap::hasObserver)
    // The callback cannot run until a decoder writes PCM, after output construction.
    private fun outputSlot(frame: Long): Int = output.renderedInput(frame)
    private val decks = Array(2) { decoder(it) }
    private val rateReturns = Array(2) { index -> ProgramRateReturn(main, ::owns,
        { output.inputPositionUs(index) }, { decks[index].playbackParameters = PlaybackParameters(it, 1f) }) }
    val player: ProgramMixPlayer
    private fun tickDelayMs(): Long {
        val active = (player.playWhenReady && player.playbackSuppressionReason == Player.PLAYBACK_SUPPRESSION_REASON_NONE) || armed || recovering
        return if (active) 50L else 500L
    }
    private fun scheduleTick(delayMs: Long = tickDelayMs()) {
        if (!owns()) return
        main.removeCallbacks(tick)
        main.postDelayed(tick, delayMs)
    }
    private val tick = object : Runnable {
        override fun run() {
            if (!owns()) return
            advance()
            scheduleTick()
        }
    }
    init {
        check(Looper.myLooper() == main.looper)
        require(initial.isNotEmpty() && initial.size <= ProgramQueue.LIMIT && startPositionMs >= 0 && startIndex in initial.indices)
        require(initial.all { it.item.mediaMetadata.extras?.getBoolean(ProgramQueue.PODCAST) != true })
        player = ProgramMixPlayer(context, output, decks, ::owns, ::decoderFailed,
            { slot -> ProgramMixPlayer.View(route.map { it.item }, indices[slot].takeIf { it in route.indices } ?: current) }, ::seek, ::editPlaylist)
        player.addListener(object : Player.Listener {
            override fun onEvents(player: Player, events: Player.Events) {
                if (events.containsAny(Player.EVENT_PLAY_WHEN_READY_CHANGED, Player.EVENT_PLAYBACK_SUPPRESSION_REASON_CHANGED)) {
                    scheduleTick(0L)
                }
            }
        })
        load(0, startIndex, startPositionMs, 1f)
        main.post(tick)
    }
    private fun decoder(index: Int): ExoPlayer {
        val renderers = object : DefaultRenderersFactory(context) {
            override fun buildAudioSink(context: Context, enableFloatOutput: Boolean, enableAudioOutputPlaybackParams: Boolean): AudioSink {
                val channels = ChannelMixingAudioProcessor().apply {
                    putChannelMixingMatrix(ChannelMixingMatrix.createForConstantGain(1, 2))
                    putChannelMixingMatrix(ChannelMixingMatrix.createForConstantGain(2, 2))
                }
                val resampler = ProgramResampler()
                return DefaultAudioSink.Builder(context).setEnableFloatOutput(false)
                    .setEnableAudioOutputPlaybackParameters(false).setAudioProcessors(arrayOf(channels, resampler))
                    .setAudioOutputProvider(output.input(index)).build()
            }
        }
        return ExoPlayer.Builder(context, renderers).setMediaSourceFactory(sources)
            .setPlaybackLooper(output.playbackLooper).setWakeMode(C.WAKE_MODE_NETWORK).build()
    }
    private fun load(slot: Int, index: Int, positionMs: Long, rate: Float) {
        rateReturns[slot].close()
        indices[slot] = index
        val item = route[index].item
        streams = streams.copyOf().also { it[slot] = ProgramPcmTap.Stream(generation,
            item.mediaMetadata.extras?.getString(ProgramQueue.KEY) ?: "",
            item.mediaMetadata.extras?.getString(ProgramQueue.PROGRAM) ?: "",
            item.mediaMetadata.extras?.getString(ProgramQueue.SOURCE) ?: "", positionMs * 1000) }
        decks[slot].setMediaItem(item, positionMs)
        decks[slot].playbackParameters = PlaybackParameters(rate, 1f)
        decks[slot].prepare()
        if (player.playWhenReady && player.playbackSuppressionReason == Player.PLAYBACK_SUPPRESSION_REASON_NONE) decks[slot].play() else decks[slot].pause()
        level(slot)
    }
    private fun level(slot: Int) {
        val extras = decks[slot].currentMediaItem?.mediaMetadata?.extras ?: return
        fun fact(key: String) = extras.getDouble(key, Double.NaN).takeIf { it.isFinite() }
        output.setInputLevel(slot, ProgramLoudness.levelFor(ProgramLoudness.Facts(
            fact(ProgramPcmProcessor.LUFS), fact(ProgramPcmProcessor.PEAK), fact(ProgramPcmProcessor.DURATION)), leveling()))
    }
    private fun advance() {
        output.takeStarvedInput()?.let { failed ->
            // Output has already ramped toward the retained input, without flushing
            // its clock. Retire the stalled decoder before planning another overlap.
            route.getOrNull(indices[failed])?.let {
                retryProgress.stalled(key(indices[failed]), decks[failed].bufferedPosition.coerceAtLeast(0) * 1000)
            }
            player.replaceInput(failed, decoder(failed)); indices[failed] = -1
            streams = streams.copyOf().also { it[failed] = null }
            armed = false; plan = null; ramp = null; pendingSince = 0; recovering = true
            changed()
        }
        val slot = output.dominantInput()
        val selected = indices[slot]
        if (selected in route.indices && selected != current) {
            current = selected; player.routeChanged(); changed()
        }
        if (player.isPlaying) {
            route.getOrNull(current)?.item?.mediaId?.let { id ->
                heard.remove(id); heard.add(id)
                if (heard.size > 80) heard.remove(heard.first())
            }
        }
        trimHistory()
        level(slot); if (indices[1 - slot] >= 0) level(1 - slot)
        val window = output.transition()
        if (armed && window != null) {
            if (output.positionUs() * 48000 / 1000000 < window.start + window.length) {
                if (output.positionUs() * 48000 / 1000000 < window.start && mixing()) refine(this)
                return
            }
            val old = window.outgoing
            indices[old] = -1; streams = streams.copyOf().also { it[old] = null }
            decks[old].pause(); decks[old].stop(); decks[old].clearMediaItems()
            rateReturns[window.incoming].start(decks[window.incoming].playbackParameters.speed)
            armed = false; plan = null; ramp = null; pendingSince = 0
        }
        if (recovering) {
            val restored = output.restoredAt() ?: return
            if (output.recoveryPending() || output.positionUs() < restored * 1000000 / 48000 + 150000) return
            recovering = false
        }
        if (!player.playWhenReady || player.playbackSuppressionReason != Player.PLAYBACK_SUPPRESSION_REASON_NONE) {
            pendingSince = 0
            return
        }
        if (current + 1 >= route.size && !armed && plan == null) {
            // Nothing follows: a deck left off normal speed by an edit returns to it.
            val speed = decks[slot].playbackParameters.speed
            if (kotlin.math.abs(speed - 1f) > 1e-6f && !rateReturns[slot].running) rateReturns[slot].start(speed.coerceIn(0.92f, 1.08f))
        }
        if (current + 1 >= route.size || armed) return
        val outgoing = decks[slot]
        val duration = outgoing.duration.takeIf { it > 0 } ?: return
        val resolved = plan ?: ProgramDjPlan.resolve(key(current), duration * 1000, route[current + 1].proposal, mixing()) ?: return
        val remainingUs = resolved.outCueUs - outgoing.currentPosition * 1000
        if (mixing() && remainingUs > 5000000L) refine(this)
        if (remainingUs > 45000000) return
        val standby = 1 - slot
        if (indices[standby] != current + 1) {
            plan = resolved; ramp = null
            // A silent preroll starts before the cue, so its seek target includes
            // the incoming deck's speed: the relation times the outgoing speed.
            val speed = resolved.inSpeed
            val prerollUs = minOf(4000000L, maxOf(0L, remainingUs - 500000), (resolved.inCueUs / speed).toLong())
            load(standby, current + 1, maxOf(0L, resolved.inCueUs - (prerollUs * speed).toLong()) / 1000, speed)
            pendingSince = android.os.SystemClock.elapsedRealtime()
            return
        }
        when (prepareOutgoing(slot, standby, resolved)) {
            Preparation.WAIT -> return
            Preparation.REPLANNED -> { changed(); return }
            Preparation.READY -> Unit
        }
        if (!output.readyInput(standby)) {
            if (pendingSince == 0L) pendingSince = android.os.SystemClock.elapsedRealtime()
            if (pendingSince > 0 && android.os.SystemClock.elapsedRealtime() - pendingSince > 15000) {
                // Never arm a missing decoder: the current input keeps its output clock.
                player.replaceInput(standby, decoder(standby)); indices[standby] = -1; pendingSince = 0
            }
            return
        }
        // A reopened request can immediately replay the same cached prefix
        // while its body is still stalled. Keep the recovered outgoing deck
        // until the incoming occurrence has made actual buffering progress.
        if (!retryProgress.ready(key(current + 1), decks[standby].bufferedPosition.coerceAtLeast(0) * 1000)) return
        if (resolved.technique == ProgramMixCurve.Technique.DIRECT || outgoing.playbackState == Player.STATE_ENDED) {
            if (output.drainedInput(slot) && output.blend(50, ProgramMixCurve.Technique.DIRECT)) { armed = true; changed() }
            return
        }
        val queuedUs = output.reservedPositionUs() - output.positionUs()
        val leadMs = ((remainingUs / outgoing.playbackParameters.speed - queuedUs) / 1000).toLong()
        // Not ready any more since the check above: the next tick tries again.
        val started = if (leadMs > 0) {
            val seekMs = streams[standby]?.positionOffsetUs ?: 0
            val prerollMs = ((resolved.inCueUs - seekMs) / resolved.inSpeed / 1000).toLong().coerceIn(0, minOf(4000, leadMs))
            output.arm(resolved.overlapUs / 1000, resolved.technique, leadMs.coerceAtMost(60000), prerollMs,
                resolved.echoDelaySeconds?.div(outgoing.playbackParameters.speed.toDouble()))
        } else output.blend(minOf(resolved.overlapUs / 1000, 1500), ProgramMixCurve.Technique.SAFE_FADE)
        if (!started) return
        armed = true
        changed()
    }
    private enum class Preparation { WAIT, REPLANNED, READY }

    /**
     * Brings the outgoing deck to the plan's speed from its own media position,
     * so a pause holds the ramp. The blend is armed only once that speed has
     * played for RAMP_SETTLE_US: the arm lead converts media to output time at
     * one constant speed. Without room for the ramp, only the incoming deck
     * moves (or the blend fades), and the standby deck is reloaded at its new
     * speed before anything of it is heard.
     */
    private fun prepareOutgoing(slot: Int, standby: Int, resolved: ProgramDjPlan.Plan): Preparation {
        if (!ProgramDjPlan.held(resolved.technique)) {
            // A fade has no beat to follow: a deck still off normal speed returns to it.
            val speed = decks[slot].playbackParameters.speed
            if (kotlin.math.abs(speed - 1f) > 1e-6f && !rateReturns[slot].running) rateReturns[slot].start(speed.coerceIn(0.92f, 1.08f))
            return Preparation.READY
        }
        val outgoing = decks[slot]
        val positionUs = outgoing.currentPosition * 1000
        val speed = outgoing.playbackParameters.speed
        val target = resolved.outRate
        if (ramp?.fromSpeed == null && kotlin.math.abs(speed - target) <= 1e-6f) { ramp = null; return Preparation.READY }
        val state = ramp ?: run {
            val start = if (resolved.rampEndUs > resolved.rampStartUs) resolved.rampStartUs else resolved.outCueUs - DEFAULT_RAMP_LEAD_US
            val end = if (resolved.rampEndUs > resolved.rampStartUs) resolved.rampEndUs else start + DEFAULT_RAMP_US
            Ramp(startUs = start, endUs = end).also { ramp = it }
        }
        if (state.settledAtUs != null) return if (output.positionUs() - state.settledAtUs!! >= RAMP_SETTLE_US) Preparation.READY else Preparation.WAIT
        if (positionUs < state.startUs) return Preparation.WAIT
        if (state.fromSpeed == null) {
            // From the speed it has now: the last blend may still be returning it.
            rateReturns[slot].close()
            val length = (state.endUs - state.startUs).coerceAtLeast(1)
            val neededUs = (kotlin.math.abs(target - speed) / ProgramDjPlan.MAX_STRETCH * length).toLong()
            if (state.endUs - positionUs < neededUs || state.startUs < 0) {
                plan = resolved.withoutRamp(speed); ramp = null
                // The standby deck was cued for the old speed: cue it again.
                rateReturns[standby].close()
                decks[standby].pause(); decks[standby].stop(); decks[standby].clearMediaItems()
                indices[standby] = -1; streams = streams.copyOf().also { it[standby] = null }
                return Preparation.REPLANNED
            }
            state.fromSpeed = speed; state.startUs = positionUs
        }
        val from = state.fromSpeed!!
        val progress = (positionUs - state.startUs).toDouble() / (state.endUs - state.startUs).coerceAtLeast(1)
        if (progress >= 1) {
            outgoing.playbackParameters = PlaybackParameters(target, 1f)
            state.settledAtUs = output.positionUs()
            return Preparation.WAIT
        }
        // Quarter-percent steps, as on the web.
        val wanted = (kotlin.math.round((from + (target - from) * ProgramDjPlan.smoothstep(progress)) * 400) / 400).toFloat()
        if (kotlin.math.abs(wanted - speed) > 1e-6f) outgoing.playbackParameters = PlaybackParameters(wanted, 1f)
        return Preparation.WAIT
    }
    private fun key(index: Int) = route[index].item.mediaMetadata.extras?.getString(ProgramQueue.KEY) ?: ""
    private fun decoderFailed(slot: Int, error: PlaybackException): Boolean {
        val other = 1 - slot
        if (!owns() || indices[other] !in route.indices || !output.readyInput(other)) return false
        main.post {
            if (!owns()) return@post
            player.replaceInput(slot, decoder(slot)); indices[slot] = -1
            streams = streams.copyOf().also { it[slot] = null }
            armed = false; plan = null; ramp = null; pendingSince = 0; recovering = output.restoredAt() != null
            // Before an overlap is armed, releasing the outgoing decoder cannot
            // restore a transition window. Promote its already prepared successor.
            if (!recovering && output.dominantInput() == slot) armed = output.blend(50, ProgramMixCurve.Technique.DIRECT)
            changed()
        }
        return true
    }
    fun seek(index: Int, positionMs: Long) {
        check(Looper.myLooper() == main.looper && owns())
        require(index in route.indices && positionMs >= 0)
        val resume = player.playWhenReady && player.playbackSuppressionReason == Player.PLAYBACK_SUPPRESSION_REASON_NONE
        output.pause(true); rateReturns.forEach { it.close() }
        decks.forEach { it.pause(); it.stop(); it.clearMediaItems() }
        output.resetTo(0)
        indices[0] = index; indices[1] = -1; current = index
        armed = false; recovering = false; plan = null; ramp = null; pendingSince = 0
        retryProgress.clear()
        load(0, index, positionMs, 1f)
        output.pause(!resume); player.routeChanged(); changed()
    }
    /** Retain every active deck; pruning metadata never touches the output clock. */
    private fun trimHistory() {
        if (route.size < ProgramQueue.LIMIT - 10 || current <= 0) return
        val retainFrom = if (armed || recovering) minOf(current, indices.filter { it >= 0 }.minOrNull() ?: current) else current
        if (retainFrom <= 0) return
        route = route.drop(retainFrom)
        current -= retainFrom
        for (slot in indices.indices) if (indices[slot] >= 0) indices[slot] -= retainFrom
        routeRevision++; player.routeChanged(); changed()
    }
    fun applyRefinement(snapshot: RouteSnapshot, proposal: ProgramDjPlan.Proposal): Boolean {
        if (!owns() || snapshot.epoch != output.epoch() || snapshot.revision != routeRevision ||
            recovering || snapshot.floor != current) return false
        if (proposal.fromKey != key(current) || current + 1 >= route.size) return false
        if (plan != null || armed) {
            if (!mixing()) return false
            val slot = output.dominantInput()
            val duration = decks[slot].duration.takeIf { it > 0 } ?: return false
            val resolved = ProgramDjPlan.resolve(key(current), duration * 1000, proposal, mixing()) ?: return false
            if (resolved.outCueUs - decks[slot].currentPosition * 1000 < 5000000) return false
            if (armed && !output.cancelArmed()) return false
            val standby = 1 - slot
            rateReturns[standby].close()
            decks[standby].pause(); decks[standby].stop(); decks[standby].clearMediaItems()
            indices[standby] = -1; streams = streams.copyOf().also { it[standby] = null }
            armed = false; plan = null; ramp = null; pendingSince = 0
        }
        route = route.toMutableList().also { it[current + 1] = it[current + 1].copy(proposal = proposal) }
        routeRevision++; changed()
        return true
    }
    fun heardIds(): Set<String> = heard.toSet()
    fun items(): List<MediaItem> = route.map { it.item }
    fun currentIndex(): Int = current
    fun protectedKeys(): Set<String> {
        if (route.isEmpty()) return emptySet()
        val live = route.subList(current, protectedIndex() + 1)
        val owners = live.mapNotNull { it.ownerKey }.toSet()
        return live.map { itemKey(it.item) }.toSet() + route.filter { itemKey(it.item) in owners || it.ownerKey in owners }.map { itemKey(it.item) }
    }
    internal fun policyRows(rows: List<Row> = route, identity: (MediaItem) -> String = ::recording) =
        rows.map { row -> ProgramDjRoutePolicy.RouteRow(itemKey(row.item), row.kind, row.ownerKey,
            ProgramQueue.requestGroup(row.item), identity(row.item)) }
    private fun recording(item: MediaItem) = (item.mediaMetadata.extras?.getString(ProgramQueue.SOURCE) ?: "") + ":" + item.mediaId
    private fun byKey(rows: List<Row>, keys: List<String>): List<Row> { val index = rows.associateBy { itemKey(it.item) }; return keys.map { index.getValue(it) } }
    /** The start of `beforeKey`'s block when a request may be queued in front of it, otherwise null. */
    fun requestDestination(beforeKey: String?): String? {
        val start = beforeKey?.let { ProgramDjRoutePolicy.block(policyRows(), it)?.first() } ?: return null
        return start.takeIf { key -> route.indexOfFirst { itemKey(it.item) == key } >= editableFrom() }
    }
    fun editBlock(action: String, index: Int, target: Int) {
        require(index in route.indices && target in route.indices)
        val rows = policyRows()
        val key = itemKey(route[index].item)
        val locked = protectedKeys()
        val next = if (action == "remove") {
            val removed = ProgramDjRoutePolicy.removed(rows, key).toSet()
            require(removed.none { it in locked }) { "A committed route block cannot be edited" }
            route.filter { itemKey(it.item) !in removed }
        } else {
            require(action == "move")
            require(ProgramDjRoutePolicy.block(rows, key)!!.none { it in locked }) { "A committed route block cannot be edited" }
            require(ProgramDjRoutePolicy.block(rows, itemKey(route[target].item))!!.none { it in locked })
            ProgramDjRoutePolicy.moveToIndex(rows, key, target, editableFrom() - 1)?.let { byKey(route, it) } ?: route
        }
        applyPlaylist(next.map { it.item }, false)
    }
    fun editableFrom(): Int = ProgramDjRoutePolicy.editableFrom(route, current, protectedIndex(), { itemKey(it.item) }, { it.ownerKey })
    private fun protectedIndex() = if (armed || recovering) maxOf(current, indices.maxOrNull() ?: current) else current
    /** Non-throwing read for observers that may race an off-thread account reset before close runs on main. */
    fun routeSnapshotOrNull(): RouteSnapshot? {
        check(Looper.myLooper() == main.looper)
        if (!owns()) return null
        return RouteSnapshot(output.epoch(), routeRevision, protectedIndex(), route.toList())
    }
    fun routeSnapshot(): RouteSnapshot = checkNotNull(routeSnapshotOrNull())
    fun refinementSnapshot(): RouteSnapshot = RouteSnapshot(output.epoch(), routeRevision, current, route.toList())
    fun snapshotCurrent(snapshot: RouteSnapshot): Boolean = owns() && snapshot.epoch == output.epoch() &&
        snapshot.revision == routeRevision && snapshot.floor == protectedIndex()
    /** Scoped edits may replace only the captured future, never a committed input. */
    fun editFuture(snapshot: RouteSnapshot, future: List<Row>): Boolean {
        if (!snapshotCurrent(snapshot)) return false
        val next = route.take(snapshot.floor + 1) + future
        applyPlaylist(next.map { it.item }, false)
        route = next; player.routeChanged(); changed()
        return true
    }
    /** The request remains queued even if musical placement is cancelled or fails. */
    fun addRequested(item: MediaItem, beforeKey: String?): RouteSnapshot = addRequestedGroup(listOf(item), beforeKey)
    /** A collection's songs requested together, queued at once; the editor then places them musically. */
    fun addRequestedGroup(items: List<MediaItem>, beforeKey: String?): RouteSnapshot {
        val insertion = ProgramDjRoutePolicy.requestInsertion(policyRows(), editableFrom() - 1, beforeKey)
        val next = route.take(insertion) + items.map { Row(it) } + route.drop(insertion)
        applyPlaylist(next.map { it.item }, false)
        return routeSnapshot()
    }
    /** Only a session replacement drops grouped requests; profile/direction/source edits keep them. */
    fun dropRequestGroups() {
        check(owns())
        val floor = protectedIndex()
        val future = route.drop(floor + 1)
        val grouped = future.filter { it.kind == "user" && ProgramQueue.requestGroup(it.item) != null }.map { itemKey(it.item) }.toSet()
        if (grouped.isEmpty()) return
        applyPlaylist((route.take(floor + 1) + future.filter { itemKey(it.item) !in grouped && it.ownerKey !in grouped }).map { it.item }, false)
    }
    /** Explicit session changes replace generated runway and retain ordinary requests (never collection-wide ones). */
    fun changeContext(item: MediaItem) {
        check(owns())
        if (armed && output.cancelArmed()) { armed = false; plan = null; ramp = null; pendingSince = 0 }
        val floor = editableFrom() - 1
        val anchor = route[floor].item
        fun sameRecording(other: MediaItem) = other.mediaId == item.mediaId &&
            other.mediaMetadata.extras?.getString(ProgramQueue.SOURCE) == item.mediaMetadata.extras?.getString(ProgramQueue.SOURCE)
        val lead = if (sameRecording(anchor) || sameRecording(route[current].item)) emptyList() else listOf(Row(item))
        // The previous context lead was this session's start, not a request.
        val future = route.drop(floor + 1).filter { itemKey(it.item) != contextLead }
        val requests = byKey(future, ProgramDjRoutePolicy.sessionSurvivors(policyRows(future), if (lead.isEmpty()) null else recording(item)))
        applyPlaylist((route.take(floor + 1) + lead + requests).map { it.item }, false)
        contextLead = lead.firstOrNull()?.item?.let(::itemKey)
    }
    fun pin(key: String) {
        check(owns())
        val parent = route.firstOrNull { itemKey(it.item) == key }?.ownerKey ?: key
        if (contextLead == parent) contextLead = null
        val index = route.indexOfFirst { itemKey(it.item) == parent }
        if (index < 0 || route[index].kind == "user") return
        route = route.toMutableList().also { it[index] = it[index].copy(kind = "user") }
        routeRevision++; changed()
    }
    private fun itemKey(item: MediaItem) = item.mediaMetadata.extras?.getString(ProgramQueue.KEY) ?: ""
    private fun editPlaylist(items: List<MediaItem>) { applyPlaylist(items, false) }
    private fun applyPlaylist(items: List<MediaItem>, force: Boolean) {
        check(Looper.myLooper() == main.looper && owns())
        require(items.size <= ProgramQueue.LIMIT && items.map(::itemKey).distinct().size == items.size)
        require(items.all { item -> itemKey(item).isNotBlank() &&
            item.mediaMetadata.extras?.getLong(ProgramPcmProcessor.GENERATION, -1) == generation &&
            item.mediaMetadata.extras?.getString(ProgramQueue.SOURCE) in listOf("local", "preview") })
        val ownerGroups = items.withIndex().filter { it.value.mediaMetadata.extras?.getString(ProgramQueue.BRIDGE_OWNER) != null }
            .groupBy { it.value.mediaMetadata.extras!!.getString(ProgramQueue.BRIDGE_OWNER)!! }
        ownerGroups.forEach { (owner, bridges) ->
            val ownerIndex = items.indexOfFirst { itemKey(it) == owner }
            require(ownerIndex >= 0 && ownerIndex == bridges.last().index + 1 &&
                bridges.zipWithNext().all { (before, after) -> after.index == before.index + 1 }) { "Orphaned or separated DJ bridge" }
        }
        val before = route.associateBy { itemKey(it.item) }
        val oldCurrent = route.getOrNull(current)?.item?.let(::itemKey)
        val slotKeys = indices.map { index -> route.getOrNull(index)?.item?.let(::itemKey) }
        if (armed && output.cancelArmed()) { armed = false; plan = null; ramp = null; pendingSince = 0 }
        val retained = items.map(::itemKey).toSet()
        if (!force) require(protectedKeys().all { it in retained }) { "A committed route owner cannot be removed" }
        if ((armed || recovering) && !force) require(slotKeys.filterNotNull().all { it in retained }) { "A committed transition cannot be removed" }
        if ((armed || recovering) && !force) {
            val committed = indices.filter { it >= 0 }.sorted().map { itemKey(route[it].item) }
            val positions = committed.map { key -> items.indexOfFirst { itemKey(it) == key } }
            require(positions.zipWithNext().all { (before, after) -> after == before + 1 }) { "A committed transition cannot be reordered" }
        }
        route = items.map { item -> before[itemKey(item)]?.copy(item = item) ?: Row(item) }
        routeRevision++
        if (items.isEmpty()) {
            player.stop(); decks.forEach { it.clearMediaItems() }; indices.fill(-1)
            armed = false; recovering = false; plan = null; ramp = null; streams = arrayOfNulls(2)
            tap.discardBuffered(); player.routeChanged(); changed(); return
        }
        val nextCurrent = items.indexOfFirst { itemKey(it) == oldCurrent }
        if (nextCurrent < 0 || force && armed && slotKeys.filterNotNull().any { it !in retained }) {
            seek(current.coerceAtMost(items.lastIndex), 0); return
        }
        current = nextCurrent
        for (slot in 0..1) {
            indices[slot] = items.indexOfFirst { itemKey(it) == slotKeys[slot] }
            if (indices[slot] >= 0 && decks[slot].currentMediaItem != items[indices[slot]]) {
                decks[slot].replaceMediaItem(0, items[indices[slot]])
            }
        }
        if (!armed) {
            val standby = 1 - output.dominantInput()
            if (indices[standby] != current + 1) {
                rateReturns[standby].close(); decks[standby].pause(); decks[standby].stop(); decks[standby].clearMediaItems()
                indices[standby] = -1; streams = streams.copyOf().also { it[standby] = null }
            }
            plan = null; ramp = null; pendingSince = 0
        }
        player.routeChanged(); changed()
    }
    fun retire(id: String) {
        val removed = route.filter { it.item.mediaId == id && it.item.mediaMetadata.extras?.getString(ProgramQueue.SOURCE) == "local" }.map { itemKey(it.item) }.toSet()
        applyPlaylist(route.filter { itemKey(it.item) !in removed && it.ownerKey !in removed }.map { it.item }, true)
    }
    /** A replan changes only uncommitted future; already rendered inputs keep their occurrence. */
    fun replaceFuture(rows: List<Row>) {
        check(owns())
        if (armed && output.cancelArmed()) { armed = false; plan = null; ramp = null; pendingSince = 0 }
        val protected = protectedIndex()
        val prefix = route.take(protected + 1)
        val committedIds = prefix.map { it.item.mediaId }.toSet()
        val candidates = rows.drop(1).filter { it.item.mediaId !in committedIds }
        val previous = route.drop(protected + 1)
        val order = requireNotNull(ProgramDjRoutePolicy.replan(
            policyRows(previous, MediaItem::mediaId), policyRows(candidates, MediaItem::mediaId),
        )) { "Not enough replacement music to preserve requested positions" }
        val future = byKey(previous + candidates, order)
        val next = prefix + future
        applyPlaylist(next.map { it.item }, false)
        route = next; player.routeChanged()
    }
    /** Append/refill never replaces either committed occurrence. */
    fun append(rows: List<Row>) {
        require(owns() && route.size + rows.size <= ProgramQueue.LIMIT)
        route = route + rows; routeRevision++; player.routeChanged(); changed()
    }
    override fun close() {
        check(Looper.myLooper() == main.looper)
        if (closed) return
        main.removeCallbacks(tick); rateReturns.forEach { it.close() }
        player.release(); closed = true
    }
}
