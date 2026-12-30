package com.soundsible.android

import android.content.Context
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.Process
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import androidx.media3.common.C
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.audio.AudioOutput
import androidx.media3.exoplayer.audio.AudioOutputProvider
import androidx.media3.exoplayer.audio.AudioTrackAudioOutputProvider
import androidx.media3.exoplayer.audio.ForwardingAudioOutput
import androidx.media3.exoplayer.audio.ForwardingAudioOutputProvider
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.roundToInt

/** Two bounded decoded inputs and exactly one programme device output. */
@UnstableApi
internal class ProgramMixOutput(
    context: Context,
    private val owns: () -> Boolean,
    private val observe: (ByteArray, Int, Int, Long) -> Unit,
    private val hasObserver: () -> Boolean = { true },
) : AutoCloseable {
    private val decodingThread = HandlerThread("soundsible-mix-decoders", Process.THREAD_PRIORITY_AUDIO).apply { isDaemon = true; start() }
    val playbackLooper: Looper = decodingThread.looper
    private val decodingHandler = Handler(playbackLooper)
    private val deviceReleased = CountDownLatch(1)
    private val provider = AudioTrackAudioOutputProvider.Builder(context).build()
    private val lock = Object()
    private val deviceLock = Any()
    private var output: AudioOutput? = null
    // Guarded by deviceLock: Media3 play() resets its timestamp poller even when already playing.
    private var outputPlaying = false
    private var config: AudioOutputProvider.OutputConfig? = null
    private val sources = arrayOfNulls<Source>(2)
    private val levels = doubleArrayOf(1.0, 1.0)
    private var localVolume = 1f
    @Volatile private var closed = false
    @Volatile private var outputEpoch = 0L
    // End of reserved output, including the batch currently being written.
    private var frames = 0L
    private var mixStart = Long.MAX_VALUE
    private var prerollStart = Long.MAX_VALUE
    private var mixLength = 1L
    private var technique = ProgramMixCurve.Technique.SAFE_FADE
    private var active = 0
    private var window: ProgramMixWindow? = null
    private var restoration: Pair<Long, Int>? = null
    private var recovery: Recovery? = null
    private var starvedSince = 0L
    private var starvedInput: Int? = null
    /** Consumed by the controller so it can retire the stalled decoder on its looper. */
    fun takeStarvedInput(): Int? = synchronized(lock) {
        starvedInput.also { starvedInput = null }
    }
    private data class Recovery(val start: Long, val length: Long, val controls: ProgramMixCurve.Controls) {
        fun at(frame: Long): ProgramMixCurve.Controls {
            val progress = ((frame - start).toDouble() / length).coerceIn(0.0, 1.0)
            return ProgramMixCurve.Controls(controls.outgoing + (1 - controls.outgoing) * progress, 0.0,
                controls.outgoingLowDb * (1 - progress), 0.0,
                controls.outgoingCutoff + (22000 - controls.outgoingCutoff) * progress, 22000.0,
                controls.echoWet * (1 - progress))
        }
    }
    private var limiter: ProgramMixLimiter? = null
    private var paused = false
    private var failure: Throwable? = null
    private val worker = Thread({ render() }, "soundsible-mix-output").apply { isDaemon = true; start() }
    fun input(index: Int): AudioOutputProvider {
        require(index in 0..1)
        return object : ForwardingAudioOutputProvider(provider) {
            override fun getFormatSupport(config: AudioOutputProvider.FormatConfig): AudioOutputProvider.FormatSupport {
                if (config.format.sampleMimeType != androidx.media3.common.MimeTypes.AUDIO_RAW || config.enableOffload || config.enableTunneling) return AudioOutputProvider.FormatSupport.UNSUPPORTED
                return super.getFormatSupport(config)
            }
            override fun getAudioOutput(config: AudioOutputProvider.OutputConfig): AudioOutput = synchronized(lock) {
                require(!closed && owns() && config.encoding == C.ENCODING_PCM_16BIT && !config.isOffload && !config.isTunneling)
                val current = this@ProgramMixOutput.config
                if (current == null) {
                    this@ProgramMixOutput.config = config
                    output = provider.getAudioOutput(config).also { device ->
                        device.setVolume(localVolume)
                        device.addListener(object : AudioOutput.Listener {
                            override fun onPositionAdvancing(playoutStartSystemTimeMs: Long) {}
                            override fun onOffloadDataRequest() {}
                            override fun onOffloadPresentationEnded() {}
                            override fun onUnderrun() {}
                            override fun onReleased() { deviceReleased.countDown() }
                        })
                    }
                    limiter = ProgramMixLimiter(config.sampleRate)
                } else require(current.sampleRate == config.sampleRate && current.channelMask == config.channelMask && current.encoding == config.encoding)
                sources[index]?.let { previous ->
                    if (index == active && !previous.released) invalidateDevice()
                    previous.released = true; previous.clearQueue()
                }
                Source(index, output!!).also { sources[index] = it; lock.notifyAll() }
            }
            override fun release() { /* The shared owner, not a deck, releases the device. */ }
        }
    }
    /** Per-deck programme level; never the device/local listening volume. */
    fun setInputLevel(index: Int, value: Double) = synchronized(lock) {
        require(index in 0..1 && value.isFinite() && value in 0.05..4.0)
        // The DJ session's tick can land after the mix failed, closed or changed
        // owner; the player reports that failure, and a level has nothing to set.
        if (closed || !owns() || failure != null) return@synchronized
        levels[index] = value
        sources[index]?.setLevel(value)
    }
    fun readyInput(index: Int): Boolean = synchronized(lock) {
        require(index in 0..1)
        val format = config ?: return@synchronized false
        val source = sources[index] ?: return@synchronized false
        !closed && owns() && failure == null && !source.released && source.playing &&
            source.queued >= format.sampleRate / 20 * Integer.bitCount(format.channelMask) * 2
    }
    fun drainedInput(index: Int): Boolean = synchronized(lock) {
        require(index in 0..1)
        val source = sources[index] ?: return@synchronized false
        val format = config ?: return@synchronized false
        source.ended && source.queued == 0 && source.clock.supplied > 0 &&
            source.clock.played(positionUs() * format.sampleRate / 1000000) == source.clock.supplied
    }
    internal fun drainState(index: Int): String = synchronized(lock) {
        val source = sources[index] ?: return@synchronized "absent"
        "ended=${source.ended}, queued=${source.queued}, supplied=${source.clock.supplied}, played=${source.clock.played(positionUs() * config!!.sampleRate / 1000000)}, playing=${source.playing}"
    }
    /**
     * False, and nothing changes, when the incoming input is not ready: the
     * decoder thread can pause or flush it after the caller's own check.
     */
    fun blend(lengthMs: Long, value: ProgramMixCurve.Technique, echoDelaySeconds: Double? = null): Boolean = synchronized(lock) {
        require(lengthMs in 50..60000 && sources.all { it != null } && mixStart == Long.MAX_VALUE)
        val rate = config!!.sampleRate
        require(recovery == null) { "Current input is recovering" }
        if (!readyInput(1 - active)) return@synchronized false
        restoration = null
        technique = value
        configureEcho(value, echoDelaySeconds)
        if (value == ProgramMixCurve.Technique.DIRECT) {
            window = ProgramMixWindow(frames, 0, active, 1 - active, outputEpoch)
            active = 1 - active; limiter?.blend(false)
            if (!paused) synchronized(deviceLock) { if (owns() && failure == null) playDevice() }
        } else {
            mixStart = frames; mixLength = lengthMs * rate / 1000; technique = value
            window = ProgramMixWindow(mixStart, mixLength, active, 1 - active, outputEpoch)
        }
        lock.notifyAll()
        true
    }
    /** Schedule against reserved output, consuming incoming preroll silently on the same clock. False as [blend]. */
    fun arm(lengthMs: Long, value: ProgramMixCurve.Technique, leadMs: Long, prerollMs: Long,
        echoDelaySeconds: Double? = null): Boolean = synchronized(lock) {
        require(value != ProgramMixCurve.Technique.DIRECT && lengthMs in 50..60000)
        require(leadMs in 1..60000 && prerollMs in 0..4000 && prerollMs <= leadMs)
        require(!closed && owns() && failure == null && recovery == null && mixStart == Long.MAX_VALUE)
        if (!readyInput(1 - active)) return@synchronized false
        val rate = config!!.sampleRate
        restoration = null
        technique = value
        configureEcho(value, echoDelaySeconds)
        mixStart = frames + leadMs * rate / 1000
        prerollStart = mixStart - prerollMs * rate / 1000
        mixLength = lengthMs * rate / 1000
        window = ProgramMixWindow(mixStart, mixLength, active, 1 - active, outputEpoch)
        lock.notifyAll()
        true
    }
    private fun configureEcho(value: ProgramMixCurve.Technique, seconds: Double?) {
        val delay = seconds?.takeIf { value == ProgramMixCurve.Technique.ECHO_CUT && it.isFinite() && it > 0 && it <= 2 }
        sources[active]?.effects?.configureEcho(delay)
    }
    /** Future route edits may cancel only PCM that has not entered the audible blend. */
    fun cancelArmed(): Boolean = synchronized(lock) {
        if (mixStart == Long.MAX_VALUE || frames > mixStart || closed || !owns()) return@synchronized false
        mixStart = Long.MAX_VALUE; prerollStart = Long.MAX_VALUE; window = null
        lock.notifyAll()
        true
    }
    fun pause(value: Boolean) = synchronized(lock) {
        paused = value; starvedSince = 0L
        synchronized(deviceLock) { if (value) pauseDevice() else playDevice() }; lock.notifyAll()
    }
    fun setVolume(value: Float) = synchronized(lock) {
        require(value.isFinite() && value in 0f..1f)
        localVolume = value
        synchronized(deviceLock) { output?.setVolume(value) }
    }
    fun error(): Throwable? = synchronized(lock) { failure }
    fun transition(): ProgramMixWindow? = synchronized(lock) { window }
    data class LiveView(val primary: Int, val secondary: Int?, val progress: Double,
        val incomingDominant: Boolean, val technique: String, val phase: String,
        val gains: List<Double>)
    /** One hardware-clock observation keeps both deck labels and gains coherent. */
    fun liveView(): LiveView = synchronized(lock) {
        val played = positionUs() * (config?.sampleRate ?: 0) / 1000000
        val current = window?.takeIf { it.epoch == outputEpoch && played < it.start + it.length }
        val primary = restoration?.takeIf { played >= it.first }?.second ?: current?.dominant(played) ?: active
        if (current == null) return@synchronized LiveView(primary, null, 0.0, false,
            technique.name.lowercase(java.util.Locale.ROOT), "idle", List(2) { if (it == primary) 1.0 else 0.0 })
        val progress = if (current.length == 0L) 1.0 else ((played - current.start).toDouble() / current.length).coerceIn(0.0, 1.0)
        val curve = ProgramMixCurve.at(technique, progress)
        LiveView(primary, 1 - primary, progress, primary == current.incoming,
            technique.name.lowercase(java.util.Locale.ROOT), if (played < current.start) "prerolling" else "crossfading",
            List(2) { if (it == current.outgoing) curve.outgoing else curve.incoming })
    }
    fun dominantInput(): Int = synchronized(lock) {
        val current = window?.takeIf { it.epoch == outputEpoch }
        val played = positionUs() * (config?.sampleRate ?: 0) / 1000000
        restoration?.takeIf { played >= it.first }?.second ?: current?.dominant(played) ?: active
    }
    fun inputPositionUs(index: Int): Long = synchronized(lock) { require(index in 0..1); sources[index]?.getPositionUs() ?: 0L }
    fun restoredAt(): Long? = synchronized(lock) { restoration?.first }
    fun recoveryPending(): Boolean = synchronized(lock) { recovery != null }
    fun epoch(): Long = outputEpoch
    fun positionUs(): Long = synchronized(deviceLock) { output?.positionUs ?: 0L }
    /** Called under deviceLock; repeated transport commands must not restart clock estimation. */
    private fun playDevice() {
        val device = output ?: return
        if (!outputPlaying) { device.play(); outputPlaying = true }
    }
    private fun pauseDevice() {
        if (outputPlaying) { output?.pause(); outputPlaying = false }
    }
    fun reservedPositionUs(): Long = synchronized(lock) { frames * 1000000 / (config?.sampleRate ?: 48000) }
    /** Explicit user navigation retires queued PCM from both inputs before loading another occurrence. */
    fun resetTo(index: Int) = synchronized(lock) {
        require(index in 0..1)
        check(!closed && owns())
        invalidateDevice()
        sources.forEach { it?.clearQueue() }
        active = index
        lock.notifyAll()
    }
    /** Capture tags follow rendered PCM; OS metadata instead follows hardware playout. */
    fun renderedInput(frame: Long): Int = synchronized(lock) {
        restoration?.takeIf { frame >= it.first }?.second
            ?: window?.takeIf { it.epoch == outputEpoch }?.dominant(frame) ?: active
    }
    /** Called with the state lock; covers flush, release and input replacement on seek. */
    private fun invalidateDevice() {
        outputEpoch++
        synchronized(deviceLock) { pauseDevice(); output?.flush() }
        frames = 0L; mixStart = Long.MAX_VALUE; prerollStart = Long.MAX_VALUE; window = null; restoration = null; recovery = null; limiter?.reset()
        starvedSince = 0L; starvedInput = null
        sources.forEach { source -> source?.let { it.clock.reset(); it.effects.reset() } }
    }
    /** Losing an incoming deck restores the retained outgoing PCM without flushing the programme. */
    private fun recoverIncoming(index: Int): Boolean {
        if (!owns() || failure != null || restoration != null) return false
        val transition = window?.takeIf { it.epoch == outputEpoch && it.incoming == index } ?: return false
        val outgoing = sources[transition.outgoing]?.takeIf { !it.released && it.playing && !(it.ended && it.queued == 0) } ?: return false
        val progress = if (transition.length == 0L) 1.0 else (frames - transition.start).toDouble() / transition.length
        val controls = ProgramMixCurve.at(technique, progress)
        return restoreInput(outgoing, controls)
    }
    /** A failed outgoing decoder must not strand a healthy already-playing incoming input. */
    private fun recoverOutgoing(index: Int): Boolean {
        if (!owns() || failure != null || restoration != null || index != active) return false
        val transition = window?.takeIf { it.epoch == outputEpoch && it.outgoing == index } ?: return false
        val incoming = sources[transition.incoming]?.takeIf { !it.released && it.playing && !(it.ended && it.queued == 0) } ?: return false
        val progress = if (transition.length == 0L) 1.0 else (frames - transition.start).toDouble() / transition.length
        val controls = ProgramMixCurve.at(technique, progress)
        return restoreInput(incoming, ProgramMixCurve.Controls(controls.incoming, 0.0,
            controls.incomingLowDb, 0.0, controls.incomingCutoff, 22000.0, 0.0))
    }
    private fun restoreInput(source: Source, controls: ProgramMixCurve.Controls): Boolean {
        active = source.index; mixStart = Long.MAX_VALUE; prerollStart = Long.MAX_VALUE
        recovery = Recovery(frames, (config!!.sampleRate * 0.15).toLong(), controls)
        restoration = frames to active
        limiter?.blend(false)
        if (!paused && source.playing) synchronized(deviceLock) { if (owns() && failure == null) playDevice() }
        lock.notifyAll()
        return true
    }
    private inner class Source(val index: Int, device: AudioOutput) : ForwardingAudioOutput(device) {
        private val ring = ProgramPcmRing(config!!.sampleRate / 5 * Integer.bitCount(config!!.channelMask) * 2)
        val queued: Int get() = ring.queuedBytes
        fun clearQueue() = ring.clear()
        val clock = ProgramDeckClock()
        var playing = false
        var released = false
        var ended = false
        val effects = ProgramDeckEffects(config!!.sampleRate, Integer.bitCount(config!!.channelMask))
        private var level = levels[index]
        private var appliedLevel = level
        private var levelFrames = 0
        private var levelStep = 0.0
        fun setLevel(value: Double) {
            level = value
            if (clock.supplied == 0L) { appliedLevel = value; levelFrames = 0 }
            else {
                levelFrames = (config!!.sampleRate / 100).coerceAtLeast(1)
                levelStep = (value - appliedLevel) / levelFrames
            }
        }
        fun nextLevel(): Double {
            if (levelFrames > 0) { appliedLevel += levelStep; if (--levelFrames == 0) appliedLevel = level }
            return appliedLevel
        }
        private val listeners = mutableSetOf<AudioOutput.Listener>()
        override fun write(buffer: ByteBuffer, encodedAccessUnitCount: Int, presentationTimeUs: Long): Boolean = synchronized(lock) {
            check(!closed && !released && failure == null && owns())
            val bytesPerFrame = Integer.bitCount(config!!.channelMask) * 2
            if (ring.write(buffer, bytesPerFrame) > 0) lock.notifyAll()
            !buffer.hasRemaining()
        }
        fun read(target: ShortArray, count: Int) {
            ring.read(target, count)
            clock.reserve(frames, count / Integer.bitCount(config!!.channelMask))
        }
        override fun play() = synchronized(lock) { playing = true; if (index == active && !paused && !released && owns() && failure == null) synchronized(deviceLock) { playDevice() }; lock.notifyAll() }
        override fun pause() = synchronized(lock) {
            playing = false
            // A decoder's ended-state pause must not truncate the shared hardware tail.
            // Programme pause remains controlled explicitly by the owner.
            // A decoder pauses as it fails/releases. Keep the programme running when
            // its other input can recover; the owner still handles an explicit pause.
            val recoverable = window?.epoch == outputEpoch && sources[1 - index]?.let {
                !it.released && it.playing && !(it.ended && it.queued == 0)
            } == true
            if (!ended && index == active && !released && sources[index] === this && !recoverable)
                synchronized(deviceLock) { pauseDevice() }
            lock.notifyAll()
        }
        override fun flush() = synchronized(lock) {
            if (released || sources[index] !== this) return@synchronized
            clearQueue(); clock.reset(); ended = false; effects.reset()
            if (index == active) {
                invalidateDevice()
                if (playing && !paused) synchronized(deviceLock) { playDevice() }
            }
            lock.notifyAll()
        }
        override fun stop() = synchronized(lock) { ended = true; lock.notifyAll() }
        override fun release() = synchronized(lock) {
            if (!released) {
                released = true; clearQueue()
                val recovered = !closed && (recoverIncoming(index) || recoverOutgoing(index))
                if (index == active && !closed && !recovered) invalidateDevice()
                listeners.forEach { it.onReleased() }
            }
            lock.notifyAll()
        }
        override fun getPositionUs(): Long = synchronized(lock) {
            clock.played(positionUs() * config!!.sampleRate / 1000000) * 1000000 / config!!.sampleRate
        }
        override fun setVolume(volume: Float) { /* Local volume belongs to the programme owner. */ }
        override fun setPlaybackParameters(playbackParams: PlaybackParameters) { require(playbackParams == PlaybackParameters.DEFAULT) }
        override fun getPlaybackParameters() = PlaybackParameters.DEFAULT
        override fun addListener(listener: AudioOutput.Listener) = synchronized(lock) { listeners.add(listener); Unit }
        override fun removeListener(listener: AudioOutput.Listener) = synchronized(lock) { listeners.remove(listener); Unit }
        override fun isStalled() = false
        override fun isOffloadedPlayback() = false
    }
    private data class Batch(val buffer: ByteBuffer, val rate: Int, val channels: Int, val start: Long, val epoch: Long)
    private fun render() {
        runCatching { Process.setThreadPriority(Process.THREAD_PRIORITY_AUDIO) }
        var firstScratch = ShortArray(0)
        var secondScratch = ShortArray(0)
        var renderBuffer = ByteBuffer.allocateDirect(0).order(ByteOrder.LITTLE_ENDIAN)
        var firstFrame = FloatArray(0)
        var secondFrame = FloatArray(0)
        var firstEffect = FloatArray(0)
        var secondEffect = FloatArray(0)
        var mixed = DoubleArray(0)
        try {
            while (true) {
                val batch = synchronized(lock) {
                    while (!closed) {
                        check(owns()) { "Programme ownership changed" }
                        val source = sources[active]
                        val format = config
                        val channels = format?.let { Integer.bitCount(it.channelMask) } ?: 0
                        var fullCount = (format?.sampleRate ?: 0) / 100 * channels
                        // No chunk crosses a cue or the end of an overlap.
                        val endOfMix = if (mixStart == Long.MAX_VALUE) Long.MAX_VALUE else mixStart + mixLength
                        val channelDivisor = channels.coerceAtLeast(1)
                        if (prerollStart > frames && prerollStart - frames < fullCount / channelDivisor) fullCount = (prerollStart - frames).toInt() * channels
                        if (mixStart > frames && mixStart - frames < fullCount / channelDivisor) fullCount = (mixStart - frames).toInt() * channels
                        if (endOfMix > frames && endOfMix - frames < fullCount / channelDivisor) fullCount = (endOfMix - frames).toInt() * channels
                        // AudioTrack's latency-adjusted clock cannot reach the last source
                        // frame on underrun. Drain with silence without ending the shared
                        // device (AudioOutput.stop cannot subsequently resume PCM playback).
                        val tail = source?.ended == true && source.queued == 0 && !drainedInput(active)
                        val count = if (source?.ended == true && !tail) minOf(fullCount, source.queued / 2) else fullCount
                        val mixing = frames >= mixStart && frames < mixStart + mixLength
                        val incoming = sources[1 - active]
                        val preroll = frames >= prerollStart && frames < mixStart
                        // A decoder can stop supplying PCM without reporting an error.
                        // Only abandon a missing input while its counterpart has a full
                        // batch ready; pause and successful batches reset the grace period.
                        val firstReady = source != null && (source.playing || source.ended) && (tail || source.queued >= fullCount * 2)
                        val secondReady = incoming?.playing == true && incoming.queued >= fullCount * 2
                        if (!paused && fullCount > 0 && (mixing || preroll) && firstReady != secondReady) {
                            val now = android.os.SystemClock.elapsedRealtime()
                            if (starvedSince == 0L) starvedSince = now
                            if (now - starvedSince >= 2000) {
                                val missing = if (firstReady) 1 - active else active
                                if (recoverIncoming(missing) || recoverOutgoing(missing)) {
                                    starvedInput = missing; starvedSince = 0L
                                    continue
                                }
                            }
                        } else starvedSince = 0L
                        if (!paused && source != null && (source.playing || source.ended) && count > 0 && (tail || source.queued >= count * 2) && (!(mixing || preroll) || incoming?.playing == true && incoming.queued >= count * 2)) {
                            starvedSince = 0L
                            if (firstScratch.size < count) firstScratch = ShortArray(count)
                            if (!tail) source.read(firstScratch, count) else firstScratch.fill(0, 0, count)
                            if (mixing || preroll) {
                                if (secondScratch.size < count) secondScratch = ShortArray(count)
                                incoming!!.read(secondScratch, count)
                            }
                            val neededBytes = count * 2
                            if (renderBuffer.capacity() < neededBytes) {
                                renderBuffer = ByteBuffer.allocateDirect(neededBytes).order(ByteOrder.LITTLE_ENDIAN)
                            }
                            renderBuffer.clear()
                            renderBuffer.limit(neededBytes)
                            if (firstFrame.size < channels) {
                                firstFrame = FloatArray(channels); secondFrame = FloatArray(channels)
                                firstEffect = FloatArray(channels); secondEffect = FloatArray(channels)
                                mixed = DoubleArray(channels)
                            }
                            limiter!!.blend(mixing)
                            repeat(count / channels) { frame ->
                                val gains = if (mixing) ProgramMixCurve.at(technique, (frames + frame - mixStart).toDouble() / mixLength) else recovery?.at(frames + frame)
                                if (frame % 48 == 0) {
                                    source.effects.configure(gains?.outgoingLowDb ?: 0.0, gains?.outgoingCutoff ?: 22000.0)
                                    if (mixing) incoming!!.effects.configure(gains!!.incomingLowDb, gains.incomingCutoff)
                                }
                                repeat(channels) { channel ->
                                    val index = frame * channels + channel
                                    firstFrame[channel] = firstScratch[index] / 32768f
                                    secondFrame[channel] = if (mixing || preroll) secondScratch[index] / 32768f else 0f
                                }
                                source.effects.frame(firstFrame, 0, firstEffect, 0, source.nextLevel(), gains?.outgoing ?: 1.0, gains?.echoWet ?: 0.0)
                                if (mixing) incoming!!.effects.frame(secondFrame, 0, secondEffect, 0, incoming.nextLevel(), gains!!.incoming, 0.0)
                                repeat(channels) { channel -> mixed[channel] = firstEffect[channel].toDouble() + if (mixing) secondEffect[channel] else 0f }
                                limiter!!.frame(mixed, channels)
                                repeat(channels) { channel -> renderBuffer.putShort((mixed[channel] * 32768).roundToInt().coerceIn(-32768, 32767).toShort()) }
                            }
                            renderBuffer.flip()
                            val start = frames
                            frames += count / channels
                            return@synchronized Batch(renderBuffer, format!!.sampleRate, channels, start, outputEpoch)
                        }
                        if (!paused && starvedSince > 0L) lock.wait(50) else lock.wait()
                    }
                    null
                } ?: return
                val copy = if (hasObserver()) {
                    ByteArray(batch.buffer.remaining()).also { batch.buffer.duplicate().get(it) }
                } else null
                val device = output ?: error("Output owner disappeared")
                check(owns()) { "Programme ownership changed" }
                while (!closed && batch.epoch == outputEpoch) {
                    val staleOrClosed = synchronized(lock) {
                        while (!closed && batch.epoch == outputEpoch && paused) {
                            check(owns())
                            lock.wait()
                        }
                        closed || batch.epoch != outputEpoch
                    }
                    if (staleOrClosed) break
                    val accepted = synchronized(deviceLock) {
                        if (closed || batch.epoch != outputEpoch) false
                        else device.write(batch.buffer, 1, batch.start * 1000000 / batch.rate)
                    }
                    if (accepted) break
                    synchronized(lock) { if (closed) return; check(owns()) }
                    Thread.sleep(4)
                }
                if (closed || batch.epoch != outputEpoch) continue
                if (copy != null && owns()) observe(copy, batch.rate, batch.channels, batch.start)
                synchronized(lock) {
                    if (batch.epoch == outputEpoch && mixStart != Long.MAX_VALUE && frames >= mixStart + mixLength) {
                        active = 1 - active; mixStart = Long.MAX_VALUE; prerollStart = Long.MAX_VALUE
                    }
                    recovery?.takeIf { batch.epoch == outputEpoch && frames >= it.start + it.length }?.let { recovery = null }
                    lock.notifyAll()
                }
            }
        } catch (_: InterruptedException) { /* Explicit owner close. */ }
        catch (problem: Throwable) {
            synchronized(lock) { failure = problem; sources.forEach { it?.clearQueue() }; synchronized(deviceLock) { pauseDevice(); output?.flush() }; lock.notifyAll() }
        }
    }
    override fun close() {
        synchronized(lock) { if (closed) return; closed = true; synchronized(deviceLock) { pauseDevice(); output?.flush() }; sources.forEach { it?.clearQueue() }; lock.notifyAll() }
        check(Looper.myLooper() != playbackLooper) { "Close the mix owner outside its decoder looper" }
        worker.interrupt(); worker.join(1000)
        val cleanup = CountDownLatch(1)
        decodingHandler.post {
            try {
                val device = output
                if (device == null) deviceReleased.countDown() else synchronized(deviceLock) { device.release() }
                provider.release()
            } finally { cleanup.countDown() }
        }
        check(cleanup.await(3, TimeUnit.SECONDS)) { "Mix resources did not release" }
        check(deviceReleased.await(3, TimeUnit.SECONDS)) { "Mix device did not release" }
        decodingThread.quitSafely(); decodingThread.join(1000)
    }
}

/** Fixed-capacity little-endian PCM16 sample ring buffer to avoid per-write direct buffer allocations. */
internal class ProgramPcmRing(private val capacityBytes: Int) {
    init { require(capacityBytes >= 2 && capacityBytes % 2 == 0) }
    private val samples = ShortArray(capacityBytes / 2)
    private var readPos = 0
    private var writePos = 0
    var queuedBytes = 0
        private set

    fun write(buffer: ByteBuffer, bytesPerFrame: Int): Int {
        require(bytesPerFrame >= 2 && bytesPerFrame % 2 == 0 && buffer.remaining() % bytesPerFrame == 0)
        val count = minOf(buffer.remaining(), capacityBytes - queuedBytes) / bytesPerFrame * bytesPerFrame
        if (count > 0) {
            val sampleCount = count / 2
            val view = buffer.duplicate().order(ByteOrder.LITTLE_ENDIAN)
            view.limit(view.position() + count)
            val shorts = view.asShortBuffer()
            val firstChunk = minOf(sampleCount, samples.size - writePos)
            shorts.get(samples, writePos, firstChunk)
            if (sampleCount > firstChunk) shorts.get(samples, 0, sampleCount - firstChunk)
            writePos = (writePos + sampleCount) % samples.size
            buffer.position(buffer.position() + count)
            queuedBytes += count
        }
        return count
    }

    fun read(target: ShortArray, sampleCount: Int) {
        require(sampleCount >= 0 && sampleCount <= target.size && sampleCount * 2 <= queuedBytes)
        if (sampleCount == 0) return
        val firstChunk = minOf(sampleCount, samples.size - readPos)
        System.arraycopy(samples, readPos, target, 0, firstChunk)
        if (sampleCount > firstChunk) System.arraycopy(samples, 0, target, firstChunk, sampleCount - firstChunk)
        readPos = (readPos + sampleCount) % samples.size
        queuedBytes -= sampleCount * 2
    }

    fun clear() {
        readPos = 0
        writePos = 0
        queuedBytes = 0
    }
}
