package com.soundsible.android

/** Paths the WebView may read with the station account's credentials. */
internal object StationArtwork {
    private val ref = Regex("[a-z][a-z0-9_]*:[A-Za-z0-9._~-]{1,2048}")
    private val imageId = Regex("[A-Za-z0-9_-]{1,2048}")

    fun isAllowed(path: List<String>): Boolean {
        if (path.firstOrNull() != "api") return false
        if (path.size >= 4 && path[1] == "static" && path[2] == "cover") return true
        if (path == listOf("api", "podcasts", "artwork")) return true
        if (path.size != 5 || path[1] != "v1" || path[2] != "media") return false
        return (path[3] == "image" && imageId.matches(path[4])) || (path[4] == "artwork" && ref.matches(path[3]))
    }
}
