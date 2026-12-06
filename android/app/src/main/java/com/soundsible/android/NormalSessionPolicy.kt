package com.soundsible.android

import org.json.JSONObject

/** Orthogonal continuation and active-program policy for a NORMAL session. */
internal data class NormalSessionPolicy(
    val radio: RadioSeed? = null,
    val autoplayOverride: Boolean? = null,
) {
    data class RadioSeed(val seed: JSONObject, val profile: String = "balanced")

    fun toWireContinuation(): JSONObject? = when {
        radio != null -> JSONObject().put("kind", "fixed").put("seed", radio.seed)
        autoplayOverride == true -> JSONObject().put("kind", "follow")
        autoplayOverride == false -> JSONObject().put("kind", "off")
        else -> null
    }

    fun legacyRadio(): JSONObject = if (radio != null) {
        JSONObject()
            .put("active", true)
            .put("seedId", radio.seed.getString("id"))
            .put("seed", radio.seed)
            .put("profile", radio.profile)
    } else {
        JSONObject().put("active", false).put("seedId", JSONObject.NULL)
    }

    companion object {
        private fun JSONObject.text(key: String): String? =
            (opt(key) as? String)?.takeIf { it.isNotBlank() }?.take(512)

        fun fromSession(session: JSONObject?): NormalSessionPolicy {
            val selection = session?.optJSONObject("continuation")
            val legacy = session?.optJSONObject("radio")
            val kind = selection?.optString("kind")
            when (kind) {
                "off" -> return NormalSessionPolicy(autoplayOverride = false)
                "follow" -> return NormalSessionPolicy(autoplayOverride = true)
            }

            val fixed = if (kind == "fixed") selection?.optJSONObject("seed") else null
            val legacyId = legacy?.takeIf { it.optBoolean("active") }?.text("seedId")
            val seed = fixed ?: legacyId?.let { id ->
                legacy?.optJSONObject("seed")?.takeIf { it.optString("id") == id }
                    ?: JSONObject().put("id", id)
            } ?: return NormalSessionPolicy()
            val id = seed.getString("id")
            require(id.isNotBlank() && id.length <= 512)
            val profile = legacy?.optString("profile", "balanced") ?: "balanced"
            require(profile in listOf("familiar", "balanced", "explore"))
            val reference = JSONObject().put("id", id)
            for (key in listOf("title", "artist", "album", "item_id", "youtube_id", "discovery_youtube_id")) {
                (seed.opt(key) as? String)?.take(512)?.let { reference.put(key, it) }
            }
            seed.optDouble("duration").takeIf { it.isFinite() && it >= 0 }?.let { reference.put("duration", it) }
            val video = reference.optString("youtube_id")
            if (seed.optString("source") == "preview" || (!seed.has("track_id") && video == id)) {
                reference.put("source", "preview").put("youtube_id", video.ifBlank { id })
            } else if (fixed != null || seed.has("track_id")) {
                reference.put("track_id", id)
            }
            return NormalSessionPolicy(radio = RadioSeed(reference, profile))
        }
    }
}
