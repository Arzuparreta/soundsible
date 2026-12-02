package com.soundsible.android

import android.content.pm.PackageManager
import androidx.core.content.FileProvider
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.sin

@RunWith(AndroidJUnit4::class)
class StandaloneTest {
    @Test
    fun importsAndPlaysWithoutAStation() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        assertEquals("com.soundsible.android.standalone.dev", context.packageName)
        assertFalse(context.packageManager.getPackageInfo(context.packageName, PackageManager.GET_PERMISSIONS)
            .requestedPermissions.orEmpty().contains("android.permission.INTERNET"))
        val title = "Standalone fixture ${System.nanoTime()}"
        val source = File(context.cacheDir, "$title.wav")
        source.writeBytes(tone())
        try {
            StandaloneLibrary(context).use { catalog ->
                val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", source)
                val before = catalog.snapshot().getJSONArray("tracks").length()
                assertTrue(catalog.import(uri))
                assertFalse(catalog.import(uri))
                assertEquals(before + 1, catalog.snapshot().getJSONArray("tracks").length())
            }
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                val ui = SharedUi(scenario)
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
                ui.eval("window.__standaloneTimer=setInterval(()=>Capacitor.Plugins.SoundsiblePlayback.state()" +
                    ".then(state=>window.__standaloneProgram=state),100)")
                ui.waitFor("window.__standaloneProgram?.ready")
                ui.eval("$row.click()")
                ui.waitFor("window.__standaloneProgram?.playing && window.__standaloneProgram?.positionMs > 0")
                ui.waitFor("__ui.control('Pause')")
                ui.eval("__ui.control('Pause').click()")
                ui.waitFor("window.__standaloneProgram?.playWhenReady === false")
            }
            StandaloneLibrary(context).use { catalog ->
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
            source.delete()
        }
    }

    private fun tone(): ByteArray {
        val rate = 8_000
        val samples = rate * 8 + (System.nanoTime() % rate).toInt()
        return ByteBuffer.allocate(44 + samples * 2).order(ByteOrder.LITTLE_ENDIAN).apply {
            put("RIFF".toByteArray()).putInt(capacity() - 8)
            put("WAVEfmt ".toByteArray()).putInt(16)
            putShort(1).putShort(1).putInt(rate).putInt(rate * 2).putShort(2).putShort(16)
            put("data".toByteArray()).putInt(samples * 2)
            repeat(samples) { putShort((sin(it * 2 * PI * 440 / rate) * 2_000).toInt().toShort()) }
        }.array()
    }
}
