package com.soundsible.android
import androidx.test.core.app.ActivityScenario
import androidx.test.platform.app.InstrumentationRegistry
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.TimeUnit
/** Unresolved occurrences can be removed or sent to a device, without library/DJ/offline actions. */
class PendingQueueMenuTest {
    @Test fun httpPendingQueueMenu() = run(InstrumentationRegistry.getArguments().getString("fixtureOrigin")!!)
    @Test fun tlsPendingQueueMenu() = run(InstrumentationRegistry.getArguments().getString("tlsOrigin")!!)
    private fun run(origin: String) {
        val connection = EngineConnection.shared(InstrumentationRegistry.getInstrumentation().targetContext)
        connection.clearSession(true); connection.configure(origin)
        connection.execute("/api/auth/login", "POST", JSONObject().put("username", "member").put("password", "android-test").toString().toRequestBody("application/json".toMediaType()),
            emptyMap(), connection.generation, "pending-menu", 15000).use { check(it.isSuccessful) { "login ${it.code}" } }
        try {
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                val ui = SharedUi(scenario)
                ui.awaitPlayer()
                ui.eval("localStorage.setItem('lang','en')"); scenario.recreate()
                ui.awaitPlayer()
                ui.watchProgram("__pendingState")
                val pending = JSONObject().put("source", "pending").put("id", "deezer:track:900002").put("title", "unresolved fixture future").put("artist", "fixture artist")
                    .put("pendingResolve", JSONObject().put("catalogItemId", "deezer:track:900002").put("artist", "fixture artist").put("title", "unresolved fixture future").put("duration", 60))
                ui.eval("window.__pendingDone=false;Capacitor.Plugins.SoundsiblePlayback.command({...window.__pendingState,action:'queue',index:0,tracks:[{source:'local',id:'member-track',title:'Current local',artist:'member artist',duration:180},$pending]}).then(()=>Capacitor.Plugins.SoundsiblePlayback.command({...window.__pendingState,action:'pause'})).then(()=>window.__pendingDone=true)")
                ui.waitFor("window.__pendingDone&&window.__pendingState.items.length===2&&window.__pendingState.items[1].source==='pending'")
                val key = ui.eval("window.__pendingState.items[0].key")
                ui.openPlayer()
                fun labels() = "JSON.stringify(__ui.menus().flatMap(m=>Array.from(m.querySelectorAll('button[data-pressable]'))).map(b=>__ui.text(b)).filter(Boolean))"
                // The current occurrence is the library's own song: its menu is the player's.
                ui.tapInPlayer("More options")
                ui.waitFor("__ui.menus().length")
                val local = ui.eval(labels())
                assertTrue("Local occurrence lost song actions: $local", local.contains("Share") && local.contains("Available offline"))
                ui.dismiss()
                ui.tapInPlayer("Queue")
                // What follows is the selection's continuation, listed when its card is opened.
                ui.waitFor("document.querySelector('[data-player-surface-open] [data-row-disclosure]')")
                ui.eval("document.querySelector('[data-player-surface-open] [data-row-disclosure]').click()")
                val pendingRow = "Array.from(document.querySelectorAll('[data-player-surface-open] [data-music-list-row]')).find(r=>__ui.visible(r)&&r.textContent.includes('unresolved fixture future'))"
                ui.waitFor(pendingRow)
                ui.eval("$pendingRow.querySelector('[data-row-menu]').click()")
                ui.waitFor("__ui.menus().length")
                // An occurrence still to be matched is a song like any other (the web resolves it on use).
                val unresolved = ui.eval(labels())
                assertTrue("Pending occurrence menu: $unresolved", unresolved.contains("Remove from queue") && unresolved.contains("Play next"))
                ui.choose("Remove from queue")
                ui.waitFor("window.__pendingState.items.length===1&&!window.__pendingState.items.some(item=>item.source==='pending')")
                assertEquals(key, ui.eval("window.__pendingState.items[0].key"))
                assertEquals("false", ui.eval("window.__pendingState.playWhenReady"))
            }
        } finally { connection.clearSession(true) }
    }
}
