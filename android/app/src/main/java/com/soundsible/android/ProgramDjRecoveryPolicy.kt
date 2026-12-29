package com.soundsible.android

import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi

/** Pure policy helpers for DJ refill exhaustion, retry cooldowns, and end-of-route recovery. */
@UnstableApi
internal object ProgramDjRecoveryPolicy {
    const val REFILL_RETRY_COOLDOWN_MS = 10_000L
    const val NEAR_END_RECOVERY_MS = 20_000L

    /**
     * Skip an automatic refill when it is already in flight, when identical
     * inputs already exhausted (unless [force] requests a recovery attempt),
     * or while a temporary failure is still cooling down.
     */
    fun shouldSkipRefill(
        marker: String,
        activeAnchor: String,
        exhaustedMarker: String,
        failedAtMs: Long,
        nowMs: Long,
        force: Boolean,
    ): Boolean {
        if (exhaustedMarker.isNotEmpty() && exhaustedMarker == marker) return true
        if (force) return false
        if (activeAnchor == marker) return true
        return failedAtMs > 0L && nowMs >= failedAtMs && nowMs - failedAtMs < REFILL_RETRY_COOLDOWN_MS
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
