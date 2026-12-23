package com.soundsible.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class HuaweiCompatTest {
    @Test
    fun detectsHuaweiAndHonorDevicesAndPackages() {
        assertTrue(HuaweiCompat.isHuaweiDevice(manufacturer = "HUAWEI", brand = "HUAWEI"))
        assertTrue(HuaweiCompat.isHuaweiDevice(manufacturer = "Other", brand = "huawei"))
        assertTrue(HuaweiCompat.isHuaweiDevice(manufacturer = "HONOR", brand = "HONOR"))
        assertFalse(HuaweiCompat.isHuaweiDevice(manufacturer = "Google", brand = "Pixel"))

        assertTrue(HuaweiCompat.isHuaweiWebView("com.huawei.webview"))
        assertFalse(HuaweiCompat.isHuaweiWebView("com.google.android.webview"))
        assertFalse(HuaweiCompat.isHuaweiWebView(null))
    }

    @Test
    fun prefersChromiumMajorFromUserAgentOverHuaweiMarketingVersion() {
        val eveUa =
            "Mozilla/5.0 (Linux; Android 10; EVE-LX9 Build/HUAWEIEVE-LX9; wv) " +
                "AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/114.0.5735.196 Mobile Safari/537.36"
        assertEquals(114, HuaweiCompat.parseChromiumMajor("114.0.5.302", eveUa))
        assertEquals(114, HuaweiCompat.parseChromiumMajor("14.0.1.200", eveUa))
        assertEquals(120, HuaweiCompat.parseChromiumMajor("120.0.6099.43", null))
        assertNull(HuaweiCompat.parseChromiumMajor(null, "CustomUA"))
    }

    @Test
    fun enforcesHuawei114AndStandard120Floors() {
        val ua114 = "Mozilla/5.0 Chrome/114.0.5735.196 Mobile Safari/537.36"
        val ua99 = "Mozilla/5.0 Chrome/99.0.4844.88 Mobile Safari/537.36"

        assertTrue(HuaweiCompat.isSupportedWebView("com.huawei.webview", "114.0.5.302", ua114))
        assertTrue(HuaweiCompat.isSupportedWebView("com.huawei.webview", "14.0.1.200", ua114))
        assertFalse(HuaweiCompat.isSupportedWebView("com.huawei.webview", "14.0.1.200", ua99))
        assertFalse(HuaweiCompat.isSupportedWebView("com.huawei.webview", "99.0.1.100", null))

        assertFalse(HuaweiCompat.isSupportedWebView("com.google.android.webview", "114.0.5735.196", ua114))
        assertTrue(HuaweiCompat.isSupportedWebView("com.google.android.webview", "120.0.6099.43", null))
    }

    @Test
    fun selectsDownsamplingOnHuaweiOlderChromiumOrLowRamDevices() {
        val ua114 = "Mozilla/5.0 Chrome/114.0.5735.196 Mobile Safari/537.36"
        val ua130 = "Mozilla/5.0 Chrome/130.0.6723.58 Mobile Safari/537.36"

        assertTrue(HuaweiCompat.shouldDownsampleArtwork(false, "com.huawei.webview", "114.0.5.302", ua114))
        assertTrue(HuaweiCompat.shouldDownsampleArtwork(false, "com.google.android.webview", "114.0.5735.196", ua114))
        assertTrue(HuaweiCompat.shouldDownsampleArtwork(true, "com.google.android.webview", "130.0.6723.58", ua130))
        assertFalse(HuaweiCompat.shouldDownsampleArtwork(false, "com.google.android.webview", "130.0.6723.58", ua130))
    }

    @Test
    fun calculatesPowerOfTwoSampleSizesForOversizedArtwork() {
        assertEquals(1, HuaweiCompat.calculateInSampleSize(512, 512, 512))
        assertEquals(1, HuaweiCompat.calculateInSampleSize(600, 600, 512))
        assertEquals(2, HuaweiCompat.calculateInSampleSize(1000, 1000, 512))
        assertEquals(2, HuaweiCompat.calculateInSampleSize(1024, 1024, 512))
        assertEquals(4, HuaweiCompat.calculateInSampleSize(2048, 2048, 512))
        assertEquals(1, HuaweiCompat.calculateInSampleSize(0, 0, 512))
    }
}
