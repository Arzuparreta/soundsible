package com.soundsible.android

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NormalSessionPolicyTest {
    @Test
    fun roundTripsAutoplayOverridesAndDefault() {
        val def = NormalSessionPolicy()
        assertNull(def.toWireContinuation())
        assertFalse(def.legacyRadio().getBoolean("active"))
        assertEquals(def, NormalSessionPolicy.fromSession(JSONObject().put("v", 1)))

        val forcedOff = NormalSessionPolicy(autoplayOverride = false)
        assertEquals("off", forcedOff.toWireContinuation()?.getString("kind"))
        assertEquals(forcedOff, NormalSessionPolicy.fromSession(
            JSONObject().put("continuation", forcedOff.toWireContinuation()),
        ))

        val forcedOn = NormalSessionPolicy(autoplayOverride = true)
        assertEquals("follow", forcedOn.toWireContinuation()?.getString("kind"))
        assertEquals(forcedOn, NormalSessionPolicy.fromSession(
            JSONObject().put("continuation", forcedOn.toWireContinuation()),
        ))
    }

    @Test
    fun roundTripsRadioSeedAndLegacyPayload() {
        val seed = JSONObject()
            .put("id", "vid12345678")
            .put("title", "Seed Song")
            .put("artist", "Artist")
            .put("youtube_id", "vid12345678")
            .put("source", "preview")
        val policy = NormalSessionPolicy(radio = NormalSessionPolicy.RadioSeed(seed, "explore"))
        val wire = policy.toWireContinuation()
        val legacy = policy.legacyRadio()
        assertEquals("fixed", wire?.getString("kind"))
        assertTrue(legacy.getBoolean("active"))
        assertEquals("vid12345678", legacy.getString("seedId"))

        val parsed = NormalSessionPolicy.fromSession(
            JSONObject().put("continuation", wire).put("radio", legacy),
        )
        assertNull(parsed.autoplayOverride)
        assertEquals("explore", parsed.radio?.profile)
        assertEquals("vid12345678", parsed.radio?.seed?.getString("id"))
        assertEquals("Seed Song", parsed.radio?.seed?.getString("title"))

        val parsedLegacyOnly = NormalSessionPolicy.fromSession(
            JSONObject().put("radio", legacy),
        )
        assertEquals("explore", parsedLegacyOnly.radio?.profile)
        assertEquals("vid12345678", parsedLegacyOnly.radio?.seed?.getString("id"))
    }
}
