package com.soundsible.android

import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import org.json.JSONArray
import org.json.JSONObject

/** Pure policy helpers for DJ refill cooldowns, backup seed planning, and end-of-route recovery. */
@UnstableApi
internal object ProgramDjRecoveryPolicy {
    const val REFILL_RETRY_COOLDOWN_MS = 10_000L
    const val NEAR_END_RECOVERY_MS = 20_000L

    fun shouldSkipRefill(
        marker: String,
        activeAnchor: String,
        failedAtMs: Long,
        nowMs: Long,
        force: Boolean,
    ): Boolean {
        if (force) return false
        if (activeAnchor == marker) return true
        return failedAtMs > 0L && nowMs >= failedAtMs && nowMs - failedAtMs < REFILL_RETRY_COOLDOWN_MS
    }

    fun shouldAllowBackupPlan(
        kind: ProgramDjPlanner.Kind,
        remainingUpcoming: Int,
        force: Boolean,
        durationMs: Long,
        positionMs: Long,
    ): Boolean {
        if (kind != ProgramDjPlanner.Kind.APPEND) return true
        if (force) return true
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

    fun firstSourceTrack(sources: JSONArray): JSONObject? {
        for (i in 0 until sources.length()) {
            val source = sources.optJSONObject(i) ?: continue
            val tracks = source.optJSONArray("tracks") ?: continue
            for (j in 0 until tracks.length()) {
                val track = tracks.optJSONObject(j) ?: continue
                val id = track.optString("id").ifBlank { track.optString("track_id").ifBlank { track.optString("youtube_id") } }
                val title = track.optString("title")
                val artist = track.optString("artist")
                if (id.isNotBlank() || (title.isNotBlank() && artist.isNotBlank())) {
                    return JSONObject(track.toString())
                }
            }
        }
        return null
    }

    fun backupPlanBody(seed: JSONObject, exclude: JSONArray, limit: Int = 8): JSONObject =
        JSONObject()
            .put("intent", "radio")
            .put("profile", "balanced")
            .put("seed", JSONObject(seed.toString()))
            .put("limit", limit.coerceIn(1, 8))
            .put("exclude", JSONArray(exclude.toString()))
}
