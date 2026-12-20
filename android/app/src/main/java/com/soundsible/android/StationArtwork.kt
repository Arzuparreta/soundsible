package com.soundsible.android

import okhttp3.HttpUrl.Companion.toHttpUrl

/** Paths the WebView may read with the station account's credentials. */
internal object StationArtwork {
    const val MAX_BYTES = 2 * 1024 * 1024
    /** Covers of the signed-in account, under filesDir. OfflineStore.clear() empties it. */
    const val DISK_DIR = "station-art"
    private val ref = Regex("[a-z][a-z0-9_]*:[A-Za-z0-9._~-]{1,2048}")
    private val imageId = Regex("[A-Za-z0-9_-]{1,2048}")

    fun isAllowed(path: List<String>): Boolean {
        if (path.firstOrNull() != "api") return false
        if (path.size >= 4 && path[1] == "static" && path[2] == "cover") return true
        if (path == listOf("api", "podcasts", "artwork")) return true
        if (path.size != 5 || path[1] != "v1" || path[2] != "media") return false
        return (path[3] == "image" && imageId.matches(path[4])) || (path[4] == "artwork" && ref.matches(path[3]))
    }

    fun sanitizeCover(value: String?): String? {
        val trimmed = value?.trim()?.takeIf { it.isNotEmpty() && it != "null" && it.length <= 2048 } ?: return null
        if (trimmed.contains('\\') || trimmed.any { it == '\r' || it == '\n' }) return null
        if (trimmed.startsWith("/api/")) {
            val pathOnly = trimmed.substringBefore('?').substringBefore('#')
            if (pathOnly.contains("..")) return null
            val segments = runCatching {
                pathOnly.split('/').filter { it.isNotEmpty() }.map { java.net.URLDecoder.decode(it, "UTF-8") }
            }.getOrNull() ?: return null
            return if (isAllowed(segments)) trimmed else null
        }
        val url = runCatching { trimmed.toHttpUrl() }.getOrNull() ?: return null
        return if (url.encodedUsername.isEmpty() && url.encodedPassword.isEmpty()) trimmed else null
    }
}
