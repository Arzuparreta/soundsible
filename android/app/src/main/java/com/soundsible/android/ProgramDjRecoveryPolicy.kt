package com.soundsible.android

import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi

/** Pure policy helpers for DJ refill exhaustion, retry backoff, and end-of-route recovery. */
@UnstableApi
internal object ProgramDjRecoveryPolicy {
    const val REFILL_RETRY_COOLDOWN_MS = 10_000L
    const val MAX_REFILL_RETRY_COOLDOWN_MS = 60_000L
    const val MAX_REFILL_TEMP_FAILURES = 4
    const val NEAR_END_RECOVERY_MS = 20_000L

    /** Growing cooldown after consecutive temporary refill failures (10s, 20s, 40s, 60s). */
    fun retryDelayMs(failureCount: Int): Long {
        if (failureCount <= 0) return REFILL_RETRY_COOLDOWN_MS
        val shift = (failureCount - 1).coerceIn(0, 3)
        return (REFILL_RETRY_COOLDOWN_MS shl shift).coerceAtMost(MAX_REFILL_RETRY_COOLDOWN_MS)
    }

    /**
     * Skip an automatic refill when identical inputs already exhausted, after
     * [MAX_REFILL_TEMP_FAILURES] temporary failures (until an explicit Retry),
     * when it is already in flight, or while a temporary failure is cooling down.
     * [force] marks the single attempt made when the route ends: the network may
     * be back long after the automatic attempts gave up.
     */
    fun shouldSkipRefill(
        marker: String,
        activeAnchor: String,
        exhaustedMarker: String,
        failedAtMs: Long,
        failureCount: Int,
        nowMs: Long,
        force: Boolean,
    ): Boolean {
        if (exhaustedMarker.isNotEmpty() && exhaustedMarker == marker) return true
        if (force) return false
        if (failureCount >= MAX_REFILL_TEMP_FAILURES) return true
        if (activeAnchor == marker) return true
        return failedAtMs > 0L && nowMs >= failedAtMs && nowMs - failedAtMs < retryDelayMs(failureCount)
    }

    /**
     * Allow the station's library recovery (`recovery: true` on `dj-plan`) only
     * when no song remains after the current one and playback is ending or
     * has ended.
     */
    fun shouldRequestRecovery(
        remainingUpcoming: Int,
        force: Boolean,
        durationMs: Long,
        positionMs: Long,
    ): Boolean {
        if (force) return remainingUpcoming <= 0
        if (remainingUpcoming > 0) return false
        return durationMs > 0L && positionMs >= 0L && (durationMs - positionMs) <= NEAR_END_RECOVERY_MS
    }

    fun shouldRepairWithReplace(editableFutureCount: Int): Boolean = editableFutureCount < 2

    fun canAutoResumeAfterRefill(
        kind: ProgramDjPlanner.Kind,
        playbackState: Int,
        playWhenReady: Boolean,
        currentIndex: Int,
        itemCount: Int,
    ): Boolean =
        kind != ProgramDjPlanner.Kind.START &&
            playbackState == Player.STATE_ENDED &&
            playWhenReady &&
            currentIndex >= 0 &&
            currentIndex + 1 < itemCount
}
