package com.soundsible.android

import androidx.media3.common.Player
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ProgramDjRecoveryPolicyTest {
    @Test fun refillSkipsActiveAnchorAndRespectsGrowingCooldownThenStopsAfterCap() {
        val marker = "track-1:queue-a"
        assertTrue(ProgramDjRecoveryPolicy.shouldSkipRefill(marker, marker, "", 0L, 0, 50_000L, force = false))
        assertFalse(ProgramDjRecoveryPolicy.shouldSkipRefill(marker, marker, "", 0L, 0, 50_000L, force = true))

        // Growing backoff across consecutive temporary failures: 10s -> 20s -> 40s -> 60s.
        assertEquals(10_000L, ProgramDjRecoveryPolicy.retryDelayMs(1))
        assertEquals(20_000L, ProgramDjRecoveryPolicy.retryDelayMs(2))
        assertEquals(40_000L, ProgramDjRecoveryPolicy.retryDelayMs(3))
        assertEquals(60_000L, ProgramDjRecoveryPolicy.retryDelayMs(4))

        assertTrue(ProgramDjRecoveryPolicy.shouldSkipRefill(marker, "", "", 45_000L, 1, 54_999L, force = false))
        assertFalse(ProgramDjRecoveryPolicy.shouldSkipRefill(marker, "", "", 45_000L, 1, 55_000L, force = false))
        assertTrue(ProgramDjRecoveryPolicy.shouldSkipRefill(marker, "", "", 45_000L, 2, 64_999L, force = false))
        assertFalse(ProgramDjRecoveryPolicy.shouldSkipRefill(marker, "", "", 45_000L, 2, 65_000L, force = false))
        assertFalse(ProgramDjRecoveryPolicy.shouldSkipRefill(marker, "", "", 45_000L, 1, 46_000L, force = true))

        // After MAX_REFILL_TEMP_FAILURES, stop retrying automatically (and on force) until explicit Retry resets count.
        assertTrue(
            ProgramDjRecoveryPolicy.shouldSkipRefill(
                marker, "", "", 45_000L, ProgramDjRecoveryPolicy.MAX_REFILL_TEMP_FAILURES, 500_000L, force = false,
            ),
        )
        assertTrue(
            ProgramDjRecoveryPolicy.shouldSkipRefill(
                marker, "", "", 45_000L, ProgramDjRecoveryPolicy.MAX_REFILL_TEMP_FAILURES, 500_000L, force = true,
            ),
        )
    }

    @Test fun exhaustedMarkerStopsRetryingIdenticalInputsEvenAfterCooldownOrForce() {
        val marker = "track-1:queue-a"
        val recoveryMarker = "track-1:queue-a:recovery"

        // Identical inputs that already exhausted stay stopped even well past cooldown.
        assertTrue(ProgramDjRecoveryPolicy.shouldSkipRefill(marker, "", marker, 1_000L, 0, 120_000L, force = false))
        // Recovery attempt at end of route uses a distinct `:recovery` marker, so it is allowed once.
        assertFalse(ProgramDjRecoveryPolicy.shouldSkipRefill(recoveryMarker, "", marker, 1_000L, 0, 120_000L, force = true))
        // Once recovery itself exhausts for the same anchor/token, it stops retrying forever.
        assertTrue(ProgramDjRecoveryPolicy.shouldSkipRefill(recoveryMarker, "", recoveryMarker, 1_000L, 0, 120_000L, force = true))
        // Changed planning inputs (new anchor/queue token) permit a new attempt.
        assertFalse(ProgramDjRecoveryPolicy.shouldSkipRefill("track-2:queue-b", "", recoveryMarker, 1_000L, 0, 120_000L, force = false))
    }

    @Test fun repairFallsBackToReplaceWhenFewerThanTwoEditableFutureTracksExist() {
        assertTrue(ProgramDjRecoveryPolicy.shouldRepairWithReplace(0))
        assertTrue(ProgramDjRecoveryPolicy.shouldRepairWithReplace(1))
        assertFalse(ProgramDjRecoveryPolicy.shouldRepairWithReplace(2))
        assertFalse(ProgramDjRecoveryPolicy.shouldRepairWithReplace(5))
    }

    @Test fun stationRecoveryIsRequestedOnlyWhenNoSongRemainsNearOrAtEnd() {
        // Songs still remain after current: never request library recovery.
        assertFalse(ProgramDjRecoveryPolicy.shouldRequestRecovery(remainingUpcoming = 1, force = false, durationMs = 20_000L, positionMs = 15_000L))
        assertFalse(ProgramDjRecoveryPolicy.shouldRequestRecovery(remainingUpcoming = 1, force = true, durationMs = 20_000L, positionMs = 15_000L))
        // Early in the final song: stay within the explicit DJ route.
        assertFalse(ProgramDjRecoveryPolicy.shouldRequestRecovery(remainingUpcoming = 0, force = false, durationMs = 60_000L, positionMs = 3_000L))
        // Final 20 seconds of the last song, or forced end-of-queue recovery.
        assertTrue(ProgramDjRecoveryPolicy.shouldRequestRecovery(remainingUpcoming = 0, force = false, durationMs = 60_000L, positionMs = 42_000L))
        assertTrue(ProgramDjRecoveryPolicy.shouldRequestRecovery(remainingUpcoming = 0, force = true, durationMs = 60_000L, positionMs = 1_000L))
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
}
