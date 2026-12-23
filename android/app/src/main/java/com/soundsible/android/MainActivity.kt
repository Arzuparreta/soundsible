package com.soundsible.android

import android.content.ComponentCallbacks2
import android.os.Bundle
import android.util.LruCache
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import com.getcapacitor.BridgeActivity
import com.getcapacitor.BridgeWebViewClient
import java.io.ByteArrayInputStream
import okhttp3.ConnectionPool
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Dns
import okhttp3.Response
import java.net.InetAddress
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

@androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])
class MainActivity : BridgeActivity() {
    private data class CachedArtwork(val mimeType: String, val bytes: ByteArray)

    private fun unavailable() = WebResourceResponse("text/plain", "utf-8", 403, "Unavailable",
        mapOf("Cache-Control" to "no-store"), ByteArrayInputStream(ByteArray(0)))

    private val connection by lazy { EngineConnection.shared(applicationContext) }
    private val diskArtPruneLock = Any()
    private val diskWriteCount = AtomicInteger(0)
    private val diskArtWriter = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "soundsible-art-cache").apply { isDaemon = true }
    }
    private val stationArtDir by lazy { java.io.File(filesDir, StationArtwork.DISK_DIR).apply { mkdirs() } }
    private val publicArtDir by lazy { java.io.File(cacheDir, "public-artwork").apply { mkdirs() } }
    private val stationArtworkCache = object : LruCache<String, CachedArtwork>(24 * 1024 * 1024) {
        override fun sizeOf(key: String, value: CachedArtwork): Int = value.bytes.size.coerceAtLeast(1)
    }
    private val publicArtworkCache = object : LruCache<String, CachedArtwork>(8 * 1024 * 1024) {
        override fun sizeOf(key: String, value: CachedArtwork): Int = value.bytes.size.coerceAtLeast(1)
    }
    private val stationArtInFlight = ConcurrentHashMap<String, CompletableFuture<CachedArtwork>>()
    private val publicArtInFlight = ConcurrentHashMap<String, CompletableFuture<CachedArtwork>>()
    private val artworkFetchPermits = Semaphore(6)
    @Volatile private var cachedProfileKey: Pair<Long, String>? = null
    @Volatile private var downsampleExternalArtwork = false
    private val externalLock = Any()
    @Volatile private var externalTransport: Pair<Long, OkHttpClient>? = null
    private val resetListener: () -> Unit = {
        cachedProfileKey = null
        stationArtworkCache.evictAll()
        publicArtworkCache.evictAll()
        stationArtInFlight.clear()
        clearStationArtDir()
        retireExternalTransport()
    }

    private fun profileKeyFor(epoch: Long): String? {
        cachedProfileKey?.takeIf { it.first == epoch }?.let { return it.second }
        val resolved = runCatching { connection.offline.profileKey(epoch) }.getOrNull() ?: return null
        if (epoch == connection.generation) cachedProfileKey = epoch to resolved
        return resolved
    }

    private inline fun <T> withArtworkPermit(block: () -> T): T {
        artworkFetchPermits.acquire()
        return try {
            block()
        } finally {
            artworkFetchPermits.release()
        }
    }

    private fun clearStationArtDir() {
        diskArtWriter.execute {
            synchronized(diskArtPruneLock) { stationArtDir.listFiles()?.forEach { it.delete() } }
        }
    }

    private fun artFileName(key: String): String =
        java.security.MessageDigest.getInstance("SHA-256").digest(key.toByteArray()).joinToString("") { "%02x".format(it) } + ".art"

    private fun sniffImageMime(bytes: ByteArray): String = when {
        bytes.size >= 8 && bytes[0] == 0x89.toByte() && bytes[1] == 0x50.toByte() && bytes[2] == 0x4E.toByte() && bytes[3] == 0x47.toByte() -> "image/png"
        bytes.size >= 12 && bytes[0] == 'R'.code.toByte() && bytes[1] == 'I'.code.toByte() && bytes[2] == 'F'.code.toByte() && bytes[3] == 'F'.code.toByte() &&
            bytes[8] == 'W'.code.toByte() && bytes[9] == 'E'.code.toByte() && bytes[10] == 'B'.code.toByte() && bytes[11] == 'P'.code.toByte() -> "image/webp"
        bytes.size >= 4 && bytes[0] == 'G'.code.toByte() && bytes[1] == 'I'.code.toByte() && bytes[2] == 'F'.code.toByte() && bytes[3] == '8'.code.toByte() -> "image/gif"
        else -> "image/jpeg"
    }

    // Reads never contend on diskArtPruneLock: writes publish through temp `.part` -> atomic rename.
    private fun readDiskArtwork(file: java.io.File): CachedArtwork? {
        if (!file.exists() || file.length() !in 1..ProgramArtwork.MAX_BYTES.toLong()) return null
        val bytes = runCatching { file.readBytes() }.getOrNull()?.takeIf { it.isNotEmpty() && it.size <= ProgramArtwork.MAX_BYTES } ?: return null
        return CachedArtwork(sniffImageMime(bytes), bytes)
    }

    private fun writeDiskArtworkAsync(dir: java.io.File, fileName: String, bytes: ByteArray, maxBytes: Long, maxFiles: Int) {
        if (bytes.isEmpty() || bytes.size > ProgramArtwork.MAX_BYTES) return
        val shouldPrune = diskWriteCount.incrementAndGet() % 12 == 0
        diskArtWriter.execute {
            synchronized(diskArtPruneLock) {
                dir.mkdirs()
                val target = java.io.File(dir, fileName)
                val temp = java.io.File(dir, "$fileName.${Thread.currentThread().id}.part")
                runCatching {
                    temp.writeBytes(bytes)
                    if (!temp.renameTo(target)) temp.delete()
                }.onFailure { temp.delete() }
                if (!shouldPrune) return@synchronized
                val files = dir.listFiles()?.filter { it.name.endsWith(".art") }?.sortedBy { it.lastModified() }?.toMutableList() ?: return@synchronized
                var total = files.sumOf { it.length() }
                while (files.size > maxFiles || total > maxBytes) {
                    val oldest = files.removeAt(0)
                    total -= oldest.length()
                    oldest.delete()
                }
            }
        }
    }

    private fun <T> coalesceArtwork(
        inFlight: ConcurrentHashMap<String, CompletableFuture<T>>,
        key: String,
        load: () -> T,
    ): T {
        val created = CompletableFuture<T>()
        val existing = inFlight.putIfAbsent(key, created)
        if (existing != null) {
            return try {
                existing.get()
            } catch (error: java.util.concurrent.ExecutionException) {
                throw (error.cause ?: error)
            }
        }
        return try {
            val loaded = load()
            created.complete(loaded)
            loaded
        } catch (failure: Throwable) {
            created.completeExceptionally(failure)
            throw failure
        } finally {
            inFlight.remove(key, created)
        }
    }

    private fun retireExternalTransport() {
        val old = synchronized(externalLock) { externalTransport?.second.also { externalTransport = null } } ?: return
        Thread {
            old.dispatcher.cancelAll()
            old.connectionPool.evictAll()
            old.dispatcher.executorService.shutdown()
        }.apply { isDaemon = true; start() }
    }

    private fun externalArtworkClient(epoch: Long): OkHttpClient = synchronized(externalLock) {
        require(connection.station && epoch == connection.generation)
        externalTransport?.takeIf { it.first == epoch }?.second?.let { return@synchronized it }
        externalTransport?.second?.let { old ->
            Thread {
                old.dispatcher.cancelAll()
                old.connectionPool.evictAll()
                old.dispatcher.executorService.shutdown()
            }.apply { isDaemon = true; start() }
        }
        val created = connection.externalClient(epoch)
            .connectionPool(ConnectionPool(10, 5, TimeUnit.MINUTES))
            .addNetworkInterceptor { chain ->
                val req = chain.request()
                if (!req.url.isHttps) {
                    val address = chain.connection()?.socket()?.inetAddress
                    require(address != null && EngineConnection.privateAddress(address))
                }
                chain.proceed(req)
            }
            .dns(Dns.SYSTEM)
            .callTimeout(8, TimeUnit.SECONDS)
            .build()
        externalTransport = epoch to created
        created
    }

    private fun <T> publicArtwork(epoch: Long, request: Request, read: (Response) -> T): T {
        var current = request.url
        for (hop in 0..3) {
            require(connection.station && epoch == connection.generation)
            require(current.scheme in setOf("http", "https") && current.encodedUsername.isEmpty() && current.encodedPassword.isEmpty())
            val hopRequest = request.newBuilder().url(current).build()
            val response = externalArtworkClient(epoch).newCall(hopRequest).execute()
            if (response.code in setOf(301, 302, 303, 307, 308)) {
                val location = response.header("Location")
                response.close()
                require(!location.isNullOrBlank() && hop < 3)
                current = current.resolve(location) ?: error("INVALID_REDIRECT")
                continue
            }
            return response.use(read)
        }
        error("TOO_MANY_REDIRECTS")
    }

    private fun readStationArtwork(initialPath: String, resourceEpoch: Long, hopsLeft: Int = 2): CachedArtwork {
        return connection.readResource(initialPath, resourceEpoch) { response ->
            if (response.code in setOf(301, 302, 303, 307, 308) && hopsLeft > 0) {
                val location = response.header("Location") ?: error("MISSING_REDIRECT")
                val base = connection.origin.toHttpUrl()
                val next = base.resolve(location) ?: error("INVALID_REDIRECT")
                require(next.scheme == base.scheme && next.host == base.host && next.port == base.port)
                require(StationArtwork.isAllowed(next.pathSegments))
                val nextPath = next.encodedPath + (next.encodedQuery?.let { "?$it" } ?: "")
                return@readResource readStationArtwork(nextPath, resourceEpoch, hopsLeft - 1)
            }
            require(response.code == 200 && response.header("Content-Type", "")!!.startsWith("image/"))
            val body = response.body ?: error("EMPTY_BODY")
            require(body.contentLength() <= ProgramArtwork.MAX_BYTES)
            val output = java.io.ByteArrayOutputStream()
            val chunk = ByteArray(8192)
            body.byteStream().use { input ->
                while (true) {
                    val count = input.read(chunk)
                    if (count < 0) break
                    require(output.size() + count <= ProgramArtwork.MAX_BYTES && resourceEpoch == connection.generation)
                    output.write(chunk, 0, count)
                }
            }
            require(resourceEpoch == connection.generation)
            CachedArtwork(response.header("Content-Type")!!.substringBefore(';'), output.toByteArray())
        }
    }

    var restoredInstance = false; private set
    override fun onCreate(savedInstanceState: Bundle?) {
        restoredInstance = savedInstanceState != null
        connection.resetListeners.add(resetListener)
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
        HuaweiCompat.apply(this, bridge.webView, bridge.errorUrl)
        downsampleExternalArtwork = HuaweiCompat.shouldDownsampleArtwork(this, bridge.webView)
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
                    else WebResourceResponse("image/jpeg", null, 200, "OK", mapOf("Cache-Control" to "no-store"), stream)
                }
                // Authenticated artwork is served at a generation-bound local URL;
                // it is never installed in the WebView cookie jar or disk cache.
                if (uri.host == "localhost" && uri.path?.startsWith("/__engine/") == true) {
                    return try {
                        val parts = uri.pathSegments
                        require(uri.scheme == "https" && uri.port == -1 && request.method == "GET")
                        require(StationArtwork.isAllowed(parts.drop(2)))
                        val resourceEpoch = parts[1].toLong()
                        require(resourceEpoch == connection.generation)
                        val path = uri.encodedPath!!.substringAfter("/__engine/$resourceEpoch") + (uri.encodedQuery?.let { "?$it" } ?: "")
                        val cacheKey = "$resourceEpoch|$path"
                        val cached = stationArtworkCache.get(cacheKey)?.takeIf { resourceEpoch == connection.generation }
                            ?: coalesceArtwork(stationArtInFlight, cacheKey) {
                                stationArtworkCache.get(cacheKey)?.takeIf { resourceEpoch == connection.generation }
                                    ?: run {
                                        val profile = profileKeyFor(resourceEpoch)
                                        val diskName = profile?.let { artFileName("$it|$path") }
                                        val diskFile = diskName?.let { java.io.File(stationArtDir, it) }
                                        diskFile?.takeIf { resourceEpoch == connection.generation }?.let { readDiskArtwork(it) }?.also { art ->
                                            stationArtworkCache.put(cacheKey, art)
                                        } ?: try {
                                            withArtworkPermit { readStationArtwork(path, resourceEpoch) }.also { art ->
                                                if (resourceEpoch == connection.generation) {
                                                    if (art.bytes.size <= 1024 * 1024) stationArtworkCache.put(cacheKey, art)
                                                    if (diskName != null) writeDiskArtworkAsync(stationArtDir, diskName, art.bytes, 24L * 1024 * 1024, 300)
                                                }
                                            }
                                        } catch (failure: java.io.IOException) {
                                            if (parts.size == 6 && parts.slice(2..4) == listOf("api", "static", "cover")) {
                                                runCatching { connection.offline.artwork(parts[5], resourceEpoch) }.getOrNull()?.let { readDiskArtwork(it) }
                                                    ?: throw failure
                                            } else throw failure
                                        }
                                    }
                            }
                        WebResourceResponse(cached.mimeType, null, 200, "OK",
                            mapOf("Cache-Control" to "no-store"), ByteArrayInputStream(cached.bytes))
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
                            artwork.download(uri.toString()) { req, read -> publicArtwork(epoch, req, read) }
                        }
                        val bounds = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
                        android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                        return WebResourceResponse(bounds.outMimeType, null, 200, "OK",
                            mapOf("Cache-Control" to "no-store", "Access-Control-Allow-Origin" to "*"),
                            ByteArrayInputStream(bytes))
                    }
                    val pubKey = uri.toString()
                    val art = publicArtworkCache.get(pubKey) ?: coalesceArtwork(publicArtInFlight, pubKey) {
                        publicArtworkCache.get(pubKey) ?: run {
                            val pubDiskKey = if (downsampleExternalArtwork) "ds${HuaweiCompat.MAX_EXTERNAL_ARTWORK_EDGE}|$pubKey" else pubKey
                            val pubName = artFileName(pubDiskKey)
                            readDiskArtwork(java.io.File(publicArtDir, pubName))?.also {
                                if (it.bytes.size <= 1024 * 1024) publicArtworkCache.put(pubKey, it)
                            } ?: withArtworkPermit {
                                publicArtwork(epoch, Request.Builder().url(pubKey).build()) {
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
                                    val rawBytes = output.toByteArray()
                                    val rawMime = it.header("Content-Type")!!.substringBefore(';')
                                    val (mime, bytes) = if (downsampleExternalArtwork) {
                                        HuaweiCompat.downsampleJpegIfNeeded(rawBytes, rawMime)
                                    } else {
                                        rawMime to rawBytes
                                    }
                                    CachedArtwork(mime, bytes).also { loaded ->
                                        if (loaded.bytes.size <= 1024 * 1024) publicArtworkCache.put(pubKey, loaded)
                                        writeDiskArtworkAsync(publicArtDir, pubName, bytes, 16L * 1024 * 1024, 160)
                                    }
                                }
                            }
                        }
                    }
                    return WebResourceResponse(art.mimeType, null, 200, "OK",
                        mapOf("Cache-Control" to "public, max-age=3600", "Access-Control-Allow-Origin" to "*"),
                        ByteArrayInputStream(art.bytes))
                } catch (_: Exception) { WebResourceResponse("text/plain", "utf-8", 404, "Not Found",
                    mapOf("Cache-Control" to "no-store"), ByteArrayInputStream(ByteArray(0))) }
                return super.shouldInterceptRequest(view, request)
            }
        })
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        when {
            level >= ComponentCallbacks2.TRIM_MEMORY_BACKGROUND || level == ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL -> {
                stationArtworkCache.evictAll()
                publicArtworkCache.evictAll()
            }
            level >= ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN || level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW -> {
                stationArtworkCache.trimToSize(stationArtworkCache.maxSize() / 4)
                publicArtworkCache.trimToSize(publicArtworkCache.maxSize() / 4)
            }
        }
    }

    override fun onDestroy() {
        connection.resetListeners.remove(resetListener)
        cachedProfileKey = null
        stationArtworkCache.evictAll()
        publicArtworkCache.evictAll()
        stationArtInFlight.clear()
        publicArtInFlight.clear()
        diskArtWriter.shutdownNow()
        retireExternalTransport()
        super.onDestroy()
    }
}
