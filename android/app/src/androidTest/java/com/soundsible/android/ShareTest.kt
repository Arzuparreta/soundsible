package com.soundsible.android

import android.app.Activity
import android.app.Instrumentation
import android.content.Intent
import androidx.test.core.app.ActivityScenario
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Assume.assumeNotNull
import org.junit.Test
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/** Intercept the OS chooser: exercise the real menu/plugin without sending to a recipient. */
class ShareTest {
    @Test fun httpSongShare() = run(InstrumentationRegistry.getArguments().getString("fixtureOrigin"))
    @Test fun tlsSongShare() = run(InstrumentationRegistry.getArguments().getString("tlsOrigin"))
    private fun run(origin: String?) {
        assumeNotNull(origin)
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val connection = EngineConnection.shared(instrumentation.targetContext)
        connection.clearSession(true)
        val captured = AtomicReference<Intent>()
        val monitor = object : Instrumentation.ActivityMonitor() {
            override fun onStartActivity(intent: Intent): Instrumentation.ActivityResult? {
                if (intent.action != Intent.ACTION_CHOOSER) return null
                captured.set(intent)
                return Instrumentation.ActivityResult(Activity.RESULT_CANCELED, null)
            }
        }
        instrumentation.addMonitor(monitor)
        try {
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                fun waitChooser(): Intent {
                    val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
                    while (captured.get() == null && System.nanoTime() < deadline) Thread.sleep(50)
                    val chooser = captured.get(); assertNotNull("No OS chooser launched", chooser)
                    @Suppress("DEPRECATION")
                    val send = chooser!!.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)!!
                    assertEquals(Intent.ACTION_SEND, send.action); assertEquals("text/plain", send.type)
                    assertFalse(send.hasExtra(Intent.EXTRA_STREAM))
                    assertEquals(0, send.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    assertFalse(send.hasExtra("generation")); assertFalse(send.hasExtra("Cookie"))
                    return send
                }
                val ui = SharedUi(scenario)
                ui.signIn(origin!!)
                ui.go("/songs"); ui.rowMenu("member private song"); ui.choose("Share")
                val plain = waitChooser(); assertEquals("member private song", plain.getStringExtra(Intent.EXTRA_TITLE))
                assertEquals("member private song — member artist", plain.getStringExtra(Intent.EXTRA_TEXT))
                captured.set(null)
                ui.eval("window.__shared=false;window.__shareError=null;Capacitor.Plugins.SoundsibleEngine.state().then(s=>{window.__shareGen=s.generation;return Capacitor.Plugins.SoundsibleShare.open({generation:s.generation,title:'Shared song',text:'Shared song — Artist',url:'https://arzuparreta.github.io/soundsible.github.io/open/#t='+btoa(JSON.stringify({v:1,kind:'music',yt:'dQw4w9WgXcQ',title:'Shared song',artist:'Artist'})).replace(/=/g,'').replace(/\\+/g,'-').replace(/\\//g,'_')})}).then(r=>window.__shared=r.opened).catch(e=>window.__shareError=e.code)")
                ui.waitFor("window.__shared || !!window.__shareError"); assertEquals("true", ui.eval("window.__shared"))
                val rich = waitChooser().getStringExtra(Intent.EXTRA_TEXT)!!
                assertTrue(rich.startsWith("Shared song — Artist\nhttps://")); assertTrue(rich.contains("/open/#t="))
                assertFalse(rich.contains(origin!!)); assertFalse(rich.contains("android_generation")); assertFalse(rich.contains("Cookie"))
                captured.set(null)
                ui.eval("window.__shareError=null;Capacitor.Plugins.SoundsibleShare.open({generation:window.__shareGen-1,title:'Stale',text:'Stale'}).catch(e=>window.__shareError=e.code)")
                ui.waitFor("!!window.__shareError"); assertEquals("\"SHARE_SESSION_CHANGED\"", ui.eval("window.__shareError")); assertNull(captured.get())
                ui.eval("window.__shareError=null;Capacitor.Plugins.SoundsibleShare.open({generation:window.__shareGen,title:'Invalid',text:'Invalid',url:'https://private.invalid/api/stream?token=synthetic'}).catch(e=>window.__shareError=e.code)")
                ui.waitFor("!!window.__shareError"); assertEquals("\"INVALID_SHARE\"", ui.eval("window.__shareError")); assertNull(captured.get())
            }
        } finally { instrumentation.removeMonitor(monitor); connection.clearSession(true) }
    }
}
