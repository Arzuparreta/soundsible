package com.soundsible.android

import androidx.core.content.FileProvider
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.assertNotNull
import org.junit.Assume.assumeNotNull
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.sin

@RunWith(AndroidJUnit4::class)
class DeviceLibraryTest {
    @Test
    fun importsAndPlaysWithoutAStation() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val connection = EngineConnection.shared(context)
        val mode = connection.mode
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        connection.clearSession(true)
        val title = "Phone library fixture ${System.nanoTime()}"
        val source = File(context.cacheDir, "$title.wav")
        source.writeBytes(tone())
        try {
            DeviceLibrary(context).use { catalog ->
                val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", source)
                val before = catalog.snapshot().getJSONArray("tracks").length()
                assertTrue(catalog.import(uri))
                assertFalse(catalog.import(uri))
                assertEquals(before + 1, catalog.snapshot().getJSONArray("tracks").length())
            }
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                val ui = SharedUi(scenario)
                ui.tap("Use music on this phone")
                ui.awaitPlayer()
                ui.waitFor("document.querySelector('#app')?.dataset.nativeApplication === '${context.packageName}'")
                ui.waitFor("!document.querySelector('input[type=url]') && __ui.control('Import audio')")
                ui.go("/playlists")
                ui.waitFor("__ui.control('New playlist')")
                ui.eval("__ui.control('New playlist').click()")
                ui.waitFor("__ui.menus().length > 0 && __ui.control('Cancel')")
                ui.eval("__ui.control('Cancel').click()")
                ui.go("/songs")
                val row = "__ui.row(${SharedUi.quote(title)})"
                ui.waitFor(row)
                ui.eval("window.__deviceTimer=setInterval(()=>Capacitor.Plugins.SoundsiblePlayback.state()" +
                    ".then(state=>window.__deviceProgram=state),100)")
                ui.waitFor("window.__deviceProgram?.ready")
                ui.eval("$row.click()")
                ui.waitFor("window.__deviceProgram?.playing && window.__deviceProgram?.positionMs > 0")
                ui.waitFor("__ui.control('Pause')")
                ui.eval("__ui.control('Pause').click()")
                ui.waitFor("window.__deviceProgram?.playWhenReady === false")
                ui.go("/settings/library-mode")
                ui.tapPrefixed("Connect to a station")
                ui.waitFor("document.querySelector('input[type=url]')")
                ui.tap("Use music on this phone")
                ui.awaitPlayer()
                ui.waitFor("__ui.control('Import audio')")
                ui.waitFor("window.__deviceProgram?.generation === ${connection.generation} && " +
                    "window.__deviceProgram?.title === ${SharedUi.quote(title)} && " +
                    "window.__deviceProgram?.positionMs > 0 && !window.__deviceProgram?.playWhenReady")
                ui.eval("clearInterval(window.__deviceTimer)")
            }
            DeviceLibrary(context).use { catalog ->
                val deadline = android.os.SystemClock.elapsedRealtime() + 5_000
                var checkpoint = catalog.readProgram()
                while (checkpoint == null && android.os.SystemClock.elapsedRealtime() < deadline) {
                    Thread.sleep(25)
                    checkpoint = catalog.readProgram()
                }
                val program = org.json.JSONObject(requireNotNull(checkpoint))
                assertEquals(title, program.getJSONArray("tracks").getJSONObject(program.getInt("index")).getString("title"))
                assertTrue(program.getLong("position") > 0)
            }
        } finally {
            instrumentation.runOnMainSync { connection.selectMode(mode) }
            source.delete()
            DeviceLibrary.shared(context).snapshot().getJSONArray("tracks").let { rows ->
                for (i in 0 until rows.length()) {
                    val row = rows.getJSONObject(i)
                    if (row.optString("title") == title) DeviceLibrary.shared(context).remove(row.getString("id"))
                }
            }
        }
    }

    @Test
    fun keepsStationAccountAndCopiesWhenUsingPhoneLibrary() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        val origin = InstrumentationRegistry.getArguments().getString("fixtureOrigin")
        assumeNotNull(origin)
        val connection = EngineConnection.shared(context)
        connection.clearSession(true)
        try {
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                val ui = SharedUi(scenario)
                ui.signIn(origin)
                val before = connection.generation
                val publicTransport = connection.externalClient(before).build()
                val identity = connection.sessionIdentity(before)
                assertNotNull(identity)
                ui.go("/playlists")
                ui.tap("Playlist options: member playlist")
                ui.choose("Available offline")
                ui.eval("window.__stationCopy=setInterval(()=>Capacitor.Plugins.SoundsibleOffline.command(" +
                    "{action:'state',generation:$before}).then(s=>window.__stationCopyReady=s.items.some(i=>i.state==='ready')).catch(()=>{}),150)")
                ui.waitFor("window.__stationCopyReady")
                ui.eval("clearInterval(window.__stationCopy)")
                ui.go("/songs")
                ui.reveal("member private song")
                ui.playRow("member private song")
                ui.waitFor("__ui.control('Pause')")
                ui.go("/settings/library-mode")
                ui.tapPrefixed("Use music on this phone")
                ui.tap("Continue")
                ui.awaitPlayer()
                ui.waitFor("__ui.control('Import audio') && !__ui.control('Pause')")
                assertTrue(connection.generation > before)
                assertEquals(AppMode.DEVICE, connection.mode)
                assertEquals(origin, connection.origin)
                assertFalse(runCatching { connection.client }.isSuccess)
                val retiredPublicCall = publicTransport.newCall(okhttp3.Request.Builder().url(origin!!).build())
                assertFalse(runCatching { retiredPublicCall.execute().close() }.isSuccess)
                assertTrue(retiredPublicCall.isCanceled())
                assertFalse(runCatching { connection.execute("/api/auth/state", "GET", null, emptyMap(),
                    connection.generation, "inactive-mode", 1000).close() }.isSuccess)
                ui.eval("fetch(location.origin+'/__engine/' + ${connection.generation} + '/api/static/cover/member-track')" +
                    ".then(r=>window.__inactiveArtworkStatus=r.status)")
                ui.waitFor("window.__inactiveArtworkStatus===403")
                ui.go("/settings/library-mode")
                ui.tapPrefixed("Use the station library")
                ui.waitFor("document.querySelector('[data-testid=android-configured] nav [data-nav-href]')")
                ui.go("/songs")
                ui.reveal("member private song")
                assertEquals(identity, connection.sessionIdentity(connection.generation))
                assertNotNull(connection.offline.local("member-track", connection.generation))
            }
        } finally {
            instrumentation.runOnMainSync { connection.selectMode(AppMode.STATION) }
            connection.clearSession(true)
        }
    }

    private fun tone(): ByteArray {
        val rate = 8_000
        val samples = rate * 30 + (System.nanoTime() % rate).toInt()
        return ByteBuffer.allocate(44 + samples * 2).order(ByteOrder.LITTLE_ENDIAN).apply {
            put("RIFF".toByteArray()).putInt(capacity() - 8)
            put("WAVEfmt ".toByteArray()).putInt(16)
            putShort(1).putShort(1).putInt(rate).putInt(rate * 2).putShort(2).putShort(16)
            put("data".toByteArray()).putInt(samples * 2)
            repeat(samples) { putShort((sin(it * 2 * PI * 440 / rate) * 2_000).toInt().toShort()) }
        }.array()
    }
}
