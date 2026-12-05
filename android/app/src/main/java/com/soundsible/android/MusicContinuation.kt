package com.soundsible.android

import org.json.JSONObject

/** The normal queue's override. A missing override uses the account default. */
internal sealed interface MusicContinuation {
    enum class QueueChoice(val wireName: String, val enabled: Boolean) : MusicContinuation {
        OFF("off", false),
        FOLLOW("follow", true);

        companion object {
            fun read(value: String?): QueueChoice? = entries.firstOrNull { it.wireName == value }
        }
    }

    data class Fixed(val seed: JSONObject, val profile: String) : MusicContinuation

    fun toWire(): JSONObject = when (this) {
        is QueueChoice -> JSONObject().put("kind", wireName)
        is Fixed -> JSONObject().put("kind", "fixed").put("seed", seed)
    }

    companion object {
        private fun JSONObject.text(key: String): String? =
            (opt(key) as? String)?.takeIf { it.isNotBlank() }?.take(512)

        fun legacyRadio(choice: MusicContinuation?): JSONObject = if (choice is Fixed) {
            JSONObject().put("active", true).put("seedId", choice.seed.getString("id"))
                .put("seed", choice.seed).put("profile", choice.profile)
        } else {
            JSONObject().put("active", false).put("seedId", JSONObject.NULL)
        }

        fun fromSession(session: JSONObject?): MusicContinuation? {
            val selection = session?.optJSONObject("continuation")
            val legacy = session?.optJSONObject("radio")
            val kind = selection?.optString("kind")
            QueueChoice.read(kind)?.let { return it }

            val fixed = if (kind == "fixed") selection?.optJSONObject("seed") else null
            val legacyId = legacy?.takeIf { it.optBoolean("active") }?.text("seedId")
            val seed = fixed ?: legacyId?.let { id ->
                legacy?.optJSONObject("seed")?.takeIf { it.optString("id") == id }
                    ?: JSONObject().put("id", id)
            } ?: return null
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
            return Fixed(reference, profile)
        }
    }
}
