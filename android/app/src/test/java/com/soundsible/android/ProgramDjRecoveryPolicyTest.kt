package com.soundsible.android

import androidx.media3.common.Player
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ProgramDjRecoveryPolicyTest {
    @Test fun refillSkipsActiveAnchorAndRespectsCooldownUnlessForced() {
        val marker = "track-1:queue-a"
        assertTrue(ProgramDjRecoveryPolicy.shouldSkipRefill(marker, marker, 0L, 50_000L, force = false))
        assertFalse(ProgramDjRecoveryPolicy.shouldSkipRefill(marker, marker, 0L, 50_000L, force = true))

        // Failed refill cools down for REFILL_RETRY_COOLDOWN_MS, then retries automatically.
        assertTrue(ProgramDjRecoveryPolicy.shouldSkipRefill(marker, "", 45_000L, 50_000L, force = false))
        assertFalse(ProgramDjRecoveryPolicy.shouldSkipRefill(marker, "", 45_000L, 55_000L, force = false))
        assertFalse(ProgramDjRecoveryPolicy.shouldSkipRefill(marker, "", 45_000L, 46_000L, force = true))
    }

    @Test fun repairFallsBackToReplaceWhenFewerThanTwoEditableFutureTracksExist() {
        assertTrue(ProgramDjRecoveryPolicy.shouldRepairWithReplace(0))
        assertTrue(ProgramDjRecoveryPolicy.shouldRepairWithReplace(1))
        assertFalse(ProgramDjRecoveryPolicy.shouldRepairWithReplace(2))
        assertFalse(ProgramDjRecoveryPolicy.shouldRepairWithReplace(5))
    }

    @Test fun backupPlanAllowsStartReplaceForcedAndNearEndButNotEarlyProactiveAppend() {
        assertTrue(ProgramDjRecoveryPolicy.shouldAllowBackupPlan(ProgramDjPlanner.Kind.START, 1, false, 60_000L, 1_000L))
        assertTrue(ProgramDjRecoveryPolicy.shouldAllowBackupPlan(ProgramDjPlanner.Kind.REPLACE, 1, false, 60_000L, 1_000L))
        assertTrue(ProgramDjRecoveryPolicy.shouldAllowBackupPlan(ProgramDjPlanner.Kind.APPEND, 0, true, 60_000L, 1_000L))
        // Proactive refill while tracks remain or early in the final track stays within the explicit DJ route.
        assertFalse(ProgramDjRecoveryPolicy.shouldAllowBackupPlan(ProgramDjPlanner.Kind.APPEND, 1, false, 20_000L, 15_000L))
        assertFalse(ProgramDjRecoveryPolicy.shouldAllowBackupPlan(ProgramDjPlanner.Kind.APPEND, 0, false, 60_000L, 3_000L))
        // Final 20 seconds of the last track triggers backup recovery before playback can stop.
        assertTrue(ProgramDjRecoveryPolicy.shouldAllowBackupPlan(ProgramDjPlanner.Kind.APPEND, 0, false, 60_000L, 42_000L))
    }

    @Test fun autoResumeRunsOnlyWhenEndedPlayingRouteReceivesNextTrack() {
        assertTrue(
            ProgramDjRecoveryPolicy.canAutoResumeAfterRefill(
                ProgramDjPlanner.Kind.APPEND,
                Player.STATE_ENDED,
                playWhenReady = true,
                currentIndex = 0,
                itemCount = 4,
            ),
        )
        assertTrue(
            ProgramDjRecoveryPolicy.canAutoResumeAfterRefill(
                ProgramDjPlanner.Kind.REPLACE,
                Player.STATE_ENDED,
                playWhenReady = true,
                currentIndex = 2,
                itemCount = 5,
            ),
        )
        assertFalse(
            ProgramDjRecoveryPolicy.canAutoResumeAfterRefill(
                ProgramDjPlanner.Kind.START,
                Player.STATE_ENDED,
                playWhenReady = true,
                currentIndex = 0,
                itemCount = 4,
            ),
        )
        assertFalse(
            ProgramDjRecoveryPolicy.canAutoResumeAfterRefill(
                ProgramDjPlanner.Kind.APPEND,
                Player.STATE_ENDED,
                playWhenReady = false,
                currentIndex = 0,
                itemCount = 4,
            ),
        )
        assertFalse(
            ProgramDjRecoveryPolicy.canAutoResumeAfterRefill(
                ProgramDjPlanner.Kind.APPEND,
                Player.STATE_READY,
                playWhenReady = true,
                currentIndex = 0,
                itemCount = 4,
            ),
        )
        assertFalse(
            ProgramDjRecoveryPolicy.canAutoResumeAfterRefill(
                ProgramDjPlanner.Kind.APPEND,
                Player.STATE_ENDED,
                playWhenReady = true,
                currentIndex = 3,
                itemCount = 4,
            ),
        )
    }

    @Test fun backupPlanExtractsFirstValidSourceTrackAndBuildsRadioFallbackBody() {
        val emptySources = JSONArray().put(JSONObject().put("tracks", JSONArray().put(JSONObject())))
        assertNull(ProgramDjRecoveryPolicy.firstSourceTrack(emptySources))

        val sources = JSONArray().put(
            JSONObject()
                .put("id", "src-1")
                .put(
                    "tracks",
                    JSONArray().put(
                        JSONObject()
                            .put("id", "abc123def45")
                            .put("youtube_id", "abc123def45")
                            .put("title", "Seed Song")
                            .put("artist", "Seed Artist")
                            .put("source", "preview"),
                    ),
                ),
        )
        val extracted = ProgramDjRecoveryPolicy.firstSourceTrack(sources)
        assertNotNull(extracted)
        assertEquals("abc123def45", extracted!!.getString("id"))

        val exclude = JSONArray().put("abc123def45").put("track-2")
        val body = ProgramDjRecoveryPolicy.backupPlanBody(extracted, exclude, limit = 12)
        assertEquals("radio", body.getString("intent"))
        assertEquals("balanced", body.getString("profile"))
        assertEquals(8, body.getInt("limit"))
        assertEquals("Seed Song", body.getJSONObject("seed").getString("title"))
        assertEquals(2, body.getJSONArray("exclude").length())
    }
}
