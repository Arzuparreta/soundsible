package com.soundsible.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class OfflineStreamTargetTest {
    @Test fun resolvesLocalStreamPath() {
        assertEquals(
            OfflineStreamTarget.TrackId("track-1"),
            OfflineStreamTarget.resolve(listOf("api", "static", "stream", "track-1"), null),
        )
    }

    @Test fun resolvesPreviewStreamYoutubeId() {
        assertEquals(
            OfflineStreamTarget.YoutubeId("dQw4w9WgXcQ"),
            OfflineStreamTarget.resolve(listOf("api", "preview", "stream", "dQw4w9WgXcQ"), null),
        )
    }

    @Test fun resolvesV1MediaWithFileSourceParam() {
        assertEquals(
            OfflineStreamTarget.TrackId("local-9"),
            OfflineStreamTarget.resolve(listOf("api", "v1", "media", "ref-abc"), "local-9"),
        )
        assertNull(OfflineStreamTarget.resolve(listOf("api", "v1", "media", "ref-abc"), null))
    }

    @Test fun ignoresUnknownOrEmptyPaths() {
        assertNull(OfflineStreamTarget.resolve(listOf("api", "static", "stream"), null))
        assertNull(OfflineStreamTarget.resolve(listOf("api", "static", "stream", ""), null))
        assertNull(OfflineStreamTarget.resolve(listOf("api", "other", "stream", "t1"), null))
    }
}
