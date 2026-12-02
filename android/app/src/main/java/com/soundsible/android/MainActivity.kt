package com.soundsible.android

import android.os.Bundle
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import com.getcapacitor.BridgeActivity
import com.getcapacitor.BridgeWebViewClient
import java.io.ByteArrayInputStream
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Dns
import okhttp3.Call
import okhttp3.Response
import java.net.InetAddress
import java.util.concurrent.TimeUnit

@androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])
class MainActivity : BridgeActivity() {
    private fun unavailable() = WebResourceResponse("text/plain", "utf-8", 403, "Unavailable",
        mapOf("Cache-Control" to "no-store"), ByteArrayInputStream(ByteArray(0)))

    private val connection by lazy { EngineConnection.shared(applicationContext) }
    private val publicArtwork = java.util.concurrent.ConcurrentHashMap.newKeySet<Call>()
    private val cancelArtwork: () -> Unit = { publicArtwork.forEach(Call::cancel) }

    private fun <T> publicArtwork(epoch: Long, request: Request, read: (Response) -> T): T {
        val client = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
            .dns(object : Dns {
                override fun lookup(hostname: String): List<InetAddress> {
                    val addresses = Dns.SYSTEM.lookup(hostname)
                    if (!request.url.isHttps) require(addresses.all { EngineConnection.privateAddress(it) })
                    return addresses
                }
            }).callTimeout(8, TimeUnit.SECONDS).build()
        val call = client.newCall(request)
        publicArtwork.add(call)
        try {
            require(connection.station && epoch == connection.generation)
            return call.execute().use(read)
        } finally {
            publicArtwork.remove(call)
            client.connectionPool.evictAll()
        }
    }

    override fun onDestroy() {
        connection.resetListeners.remove(cancelArtwork)
        cancelArtwork()
        super.onDestroy()
    }

    var restoredInstance = false; private set
    override fun onCreate(savedInstanceState: Bundle?) {
        restoredInstance = savedInstanceState != null
        registerPlugin(AppearancePlugin::class.java)
        registerPlugin(FeedbackPlugin::class.java)
        registerPlugin(ClipboardPlugin::class.java)
        registerPlugin(SharePlugin::class.java)
        registerPlugin(PlaybackPlugin::class.java)
        registerPlugin(AppModePlugin::class.java)
        registerPlugin(DeviceLibraryPlugin::class.java)
        registerPlugin(EnginePlugin::class.java)
        registerPlugin(ImportPlugin::class.java)
        registerPlugin(OfflinePlugin::class.java)
        super.onCreate(savedInstanceState)
        connection.resetListeners.add(cancelArtwork)
        bridge.setWebViewClient(object : BridgeWebViewClient(bridge) {
            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                val uri = request.url
                val epoch = connection.generation
                if (!connection.station) {
                    val parts = uri.pathSegments
                    if (uri.scheme != "https" || uri.host != "localhost" || uri.port != -1) return unavailable()
                    if (parts.firstOrNull() == "__engine") return unavailable()
                    if (parts.firstOrNull() != "__local-artwork") return super.shouldInterceptRequest(view, request)
                    if (request.method != "GET" || parts.size != 2) return unavailable()
                    val library = DeviceLibrary.shared(applicationContext)
                    val stream = runCatching { library.artwork(parts[1])?.inputStream() }.getOrNull()
                    return if (stream == null) WebResourceResponse("text/plain", "UTF-8", 404,
                        "Not Found", emptyMap(), ByteArrayInputStream(byteArrayOf()))
                    else WebResourceResponse("image/jpeg", null, stream)
                }
                // Authenticated artwork is served at a generation-bound local URL;
                // it is never installed in the WebView cookie jar or disk cache.
                if (uri.host == "localhost" && uri.path?.startsWith("/__engine/") == true) {
                    return try {
                        val parts = uri.pathSegments
                        // Library covers, and podcast artwork the engine fetches for the page.
                        require(parts.size >= 5 && parts[2] == "api" && (
                            parts.size >= 6 && parts[3] == "static" && parts[4] == "cover" ||
                            parts.size == 5 && parts[3] == "podcasts" && parts[4] == "artwork"))
                        val resourceEpoch = parts[1].toLong()
                        val path = uri.encodedPath!!.substringAfter("/__engine/$resourceEpoch") + (uri.encodedQuery?.let { "?$it" } ?: "")
                        connection.readResource(path, resourceEpoch) {
                            require(it.body != null && it.body!!.contentLength() <= ProgramArtwork.MAX_BYTES)
                            val output = java.io.ByteArrayOutputStream()
                            val chunk = ByteArray(8192)
                            it.body!!.byteStream().use { input ->
                                while (true) {
                                    val count = input.read(chunk)
                                    if (count < 0) break
                                    require(output.size() + count <= ProgramArtwork.MAX_BYTES && resourceEpoch == connection.generation)
                                    output.write(chunk, 0, count)
                                }
                            }
                            val bytes = output.toByteArray()
                            require(resourceEpoch == connection.generation)
                            require(it.code == 200 && it.header("Content-Type", "")!!.startsWith("image/"))
                            WebResourceResponse(it.header("Content-Type")!!.substringBefore(';'), null, 200, "OK",
                                mapOf("Cache-Control" to "no-store"), ByteArrayInputStream(bytes))
                        }
                    } catch (_: Exception) { WebResourceResponse("text/plain", "utf-8", 403, "Unavailable",
                        mapOf("Cache-Control" to "no-store"), ByteArrayInputStream(ByteArray(0))) }
                }
                // All network I/O belongs to the native transport. Remote pages,
                // embeds and images cannot inherit credentials or access the bridge.
                if (uri.host != "localhost") return try {
                    require(request.method == "GET" && uri.userInfo == null && uri.scheme in setOf("http", "https"))
                    if (uri.path?.startsWith("/v1/artwork/") == true) {
                        val parts = uri.pathSegments
                        require(parts.size == 4 && parts[2].matches(Regex("^[A-Za-z0-9_-]{12,64}$")))
                        val bytes = LiveArtwork("${uri.scheme}://${uri.authority}", parts[2]).use { artwork ->
                            artwork.download(uri.toString()) { request, read -> publicArtwork(epoch, request, read) }
                        }
                        val bounds = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
                        android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                        return WebResourceResponse(bounds.outMimeType, null, 200, "OK", mapOf("Cache-Control" to "no-store"), ByteArrayInputStream(bytes))
                    }
                    publicArtwork(epoch, Request.Builder().url(uri.toString()).build()) {
                        require(it.code == 200 && it.header("Content-Type", "")!!.startsWith("image/"))
                        val input = it.body!!.byteStream()
                        val output = java.io.ByteArrayOutputStream()
                        val chunk = ByteArray(8192)
                        while (true) {
                            val count = input.read(chunk)
                            if (count < 0) break
                            require(output.size() + count <= 8 * 1024 * 1024)
                            output.write(chunk, 0, count)
                        }
                        val bytes = output.toByteArray() // No session/header/cache on external artwork.
                        WebResourceResponse(it.header("Content-Type")!!.substringBefore(';'), null, 200, "OK",
                            mapOf("Cache-Control" to "no-store"), ByteArrayInputStream(bytes))
                    }
                } catch (_: Exception) { WebResourceResponse("text/plain", "utf-8", ByteArrayInputStream(ByteArray(0))) }
                return super.shouldInterceptRequest(view, request)
            }
        })
    }
}
