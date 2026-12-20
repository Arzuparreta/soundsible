package com.soundsible.android

/** Maps an engine stream URI path and query parameter to the offline copy lookup key. */
internal sealed class OfflineStreamTarget {
    data class TrackId(val id: String) : OfflineStreamTarget()
    data class YoutubeId(val videoId: String) : OfflineStreamTarget()

    companion object {
        fun resolve(pathSegments: List<String>, fileSourceQuery: String?): OfflineStreamTarget? {
            if (pathSegments.size != 4) return null
            val tail = pathSegments.last().takeIf { it.isNotBlank() } ?: return null
            return when (pathSegments.take(3)) {
                listOf("api", "static", "stream") -> TrackId(tail)
                listOf("api", "preview", "stream") -> YoutubeId(tail)
                listOf("api", "v1", "media") -> fileSourceQuery?.takeIf { it.isNotBlank() }?.let(::TrackId)
                else -> null
            }
        }
    }
}
