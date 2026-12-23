package com.soundsible.android

import android.app.Activity
import android.app.ActivityManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Build
import android.webkit.WebSettings
import android.webkit.WebView
import java.io.ByteArrayOutputStream

/**
 * Compatibility and memory-relief layer for Huawei / Honor EMUI & HarmonyOS devices
 * and `com.huawei.webview`.
 *
 * Huawei WebView (`hwschromium`) on EMUI 10-12 is pinned at Chromium 114 without Google Play
 * WebView updates, while HarmonyOS builds may report a 14.x package version string wrapping
 * a Chromium engine. This layer resolves the underlying Chromium engine version, disables
 * EMUI force-dark tinting and redundant safe-browsing checks on local WebView pages,
 * downsamples oversized external cover art to curb Mali/Kirin GPU texture memory pressure,
 * and redirects genuinely obsolete pre-114 Huawei WebViews to the standalone update page.
 */
internal object HuaweiCompat {
    const val HUAWEI_WEBVIEW_PACKAGE = "com.huawei.webview"
    const val MIN_HUAWEI_CHROMIUM_MAJOR = 114
    const val MIN_STANDARD_WEBVIEW_MAJOR = 120
    const val MAX_EXTERNAL_ARTWORK_EDGE = 512

    private val chromeVersionPattern = Regex("""\bChrome/(\d+)""")
    private val leadingVersionPattern = Regex("""(\d+)""")

    fun isHuaweiDevice(
        manufacturer: String? = Build.MANUFACTURER,
        brand: String? = Build.BRAND,
    ): Boolean =
        manufacturer.equals("huawei", ignoreCase = true) ||
            brand.equals("huawei", ignoreCase = true) ||
            manufacturer.equals("honor", ignoreCase = true) ||
            brand.equals("honor", ignoreCase = true)

    fun isHuaweiWebView(packageName: String?): Boolean = packageName == HUAWEI_WEBVIEW_PACKAGE

    fun parseChromiumMajor(versionName: String?, userAgent: String?): Int? {
        val uaMajor = userAgent?.let { chromeVersionPattern.find(it)?.groupValues?.getOrNull(1)?.toIntOrNull() }
        if (uaMajor != null) return uaMajor
        return versionName?.let { leadingVersionPattern.find(it)?.groupValues?.getOrNull(1)?.toIntOrNull() }
    }

    fun isSupportedWebView(packageName: String?, versionName: String?, userAgent: String?): Boolean {
        val major = parseChromiumMajor(versionName, userAgent) ?: return packageName == null
        return if (isHuaweiWebView(packageName)) {
            major >= MIN_HUAWEI_CHROMIUM_MAJOR
        } else {
            major >= MIN_STANDARD_WEBVIEW_MAJOR
        }
    }

    fun shouldDownsampleArtwork(
        isLowRamDevice: Boolean,
        packageName: String?,
        versionName: String?,
        userAgent: String?,
    ): Boolean {
        if (isLowRamDevice || isHuaweiWebView(packageName)) return true
        val major = parseChromiumMajor(versionName, userAgent)
        return major != null && major < MIN_STANDARD_WEBVIEW_MAJOR
    }

    fun shouldDownsampleArtwork(context: Context, webView: WebView): Boolean {
        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        val isLowRam = am?.isLowRamDevice == true
        val pkg = WebView.getCurrentWebViewPackage()
        val ua = runCatching { webView.settings.userAgentString }.getOrNull()
        return shouldDownsampleArtwork(isLowRam, pkg?.packageName, pkg?.versionName, ua)
    }

    fun calculateInSampleSize(width: Int, height: Int, maxEdge: Int): Int {
        if (width <= 0 || height <= 0 || maxEdge <= 0) return 1
        val longest = maxOf(width, height)
        if (longest <= maxEdge) return 1
        var sample = 1
        while (longest / (sample * 2) >= maxEdge) {
            sample *= 2
        }
        return if (longest / sample > (maxEdge * 3) / 2) sample * 2 else sample
    }

    fun downsampleJpegIfNeeded(
        bytes: ByteArray,
        mimeType: String,
        maxEdge: Int = MAX_EXTERNAL_ARTWORK_EDGE,
    ): Pair<String, ByteArray> {
        if (!mimeType.equals("image/jpeg", ignoreCase = true) && !mimeType.equals("image/jpg", ignoreCase = true)) {
            return mimeType to bytes
        }
        return runCatching {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            val width = bounds.outWidth
            val height = bounds.outHeight
            if (width <= maxEdge && height <= maxEdge) return@runCatching mimeType to bytes
            val sampleSize = calculateInSampleSize(width, height, maxEdge)
            val decodeOpts = BitmapFactory.Options().apply {
                inSampleSize = sampleSize
                inPreferredConfig = Bitmap.Config.RGB_565
            }
            val decoded = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, decodeOpts)
                ?: return@runCatching mimeType to bytes
            try {
                val out = ByteArrayOutputStream(bytes.size / 2)
                if (!decoded.compress(Bitmap.CompressFormat.JPEG, 85, out)) {
                    return@runCatching mimeType to bytes
                }
                val resized = out.toByteArray()
                if (resized.isNotEmpty() && resized.size < bytes.size) {
                    "image/jpeg" to resized
                } else {
                    mimeType to bytes
                }
            } finally {
                decoded.recycle()
            }
        }.getOrElse { mimeType to bytes }
    }

    fun apply(activity: Activity, webView: WebView, errorUrl: String?) {
        disableForceDark(activity, webView)
        val pkg = WebView.getCurrentWebViewPackage() ?: return
        if (!isHuaweiWebView(pkg.packageName)) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            runCatching { webView.settings.safeBrowsingEnabled = false }
        }
        val ua = runCatching { webView.settings.userAgentString }.getOrNull()
        if (!isSupportedWebView(pkg.packageName, pkg.versionName, ua) && !errorUrl.isNullOrBlank()) {
            webView.stopLoading()
            webView.loadUrl(errorUrl)
        }
    }

    private fun disableForceDark(activity: Activity, webView: WebView) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            activity.window?.decorView?.isForceDarkAllowed = false
            webView.isForceDarkAllowed = false
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            runCatching { webView.settings.isAlgorithmicDarkeningAllowed = false }
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            @Suppress("DEPRECATION")
            runCatching { webView.settings.forceDark = WebSettings.FORCE_DARK_OFF }
        }
    }
}
