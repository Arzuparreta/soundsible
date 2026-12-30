package com.soundsible.android

import androidx.media3.common.Player
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ProgramMixPlayerStateTest {
    @Test fun lastRouteSongStaysReadyUntilTailDrainsThenInvalidatesToEnded() {
        // Deck is playing the last song on slot 0.
        var lastSlot = 0
        var lastReportedState = resolveMixPlaybackState(
            hasItems = true,
            hasFailure = false,
            deckState = Player.STATE_READY,
            drained = false,
        )
        assertEquals(Player.STATE_READY, lastReportedState)

        // Decoder reaches STATE_ENDED before the mixer hardware tail finishes draining.
        val beforeDrain = resolveMixPlaybackState(
            hasItems = true,
            hasFailure = false,
            deckState = Player.STATE_ENDED,
            drained = false,
        )
        assertEquals(Player.STATE_READY, beforeDrain)
        lastReportedState = beforeDrain

        // Dominant slot is unchanged while tail is still draining -> no tick invalidation needed.
        assertFalse(shouldInvalidateMixTick(0, lastSlot, beforeDrain, lastReportedState))

        // Hardware tail drains: tick must invalidate even though dominant slot is still 0.
        val afterDrain = resolveMixPlaybackState(
            hasItems = true,
            hasFailure = false,
            deckState = Player.STATE_ENDED,
            drained = true,
        )
        assertEquals(Player.STATE_ENDED, afterDrain)
        assertTrue(shouldInvalidateMixTick(0, lastSlot, afterDrain, lastReportedState))

        // Once getState() reports STATE_ENDED, subsequent ticks stop invalidating.
        lastSlot = 0
        lastReportedState = afterDrain
        assertFalse(shouldInvalidateMixTick(0, lastSlot, afterDrain, lastReportedState))
    }

    @Test fun dominantSlotChangeStillInvalidatesWhenStateIsUnchanged() {
        assertTrue(shouldInvalidateMixTick(1, 0, Player.STATE_READY, Player.STATE_READY))
        assertFalse(shouldInvalidateMixTick(1, 1, Player.STATE_READY, Player.STATE_READY))
    }

    @Test fun emptyOrFailedPlayerReportsIdleRegardlessOfDeckOrDrain() {
        assertEquals(
            Player.STATE_IDLE,
            resolveMixPlaybackState(hasItems = false, hasFailure = false, deckState = Player.STATE_ENDED, drained = true),
        )
        assertEquals(
            Player.STATE_IDLE,
            resolveMixPlaybackState(hasItems = true, hasFailure = true, deckState = Player.STATE_READY, drained = false),
        )
    }
}
