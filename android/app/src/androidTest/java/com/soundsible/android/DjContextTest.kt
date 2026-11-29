package com.soundsible.android

import androidx.media3.common.util.UnstableApi
import androidx.test.core.app.ActivityScenario
import androidx.test.platform.app.InstrumentationRegistry
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Assume.assumeNotNull
import org.junit.Test
import java.util.concurrent.TimeUnit

/** Shell edits retain playback; external selections replace the session and start immediately. */
@UnstableApi
class DjContextTest {
    @Test fun httpSongContext() = run(InstrumentationRegistry.getArguments().getString("fixtureOrigin"))
    @Test fun tlsSongContext() = run(InstrumentationRegistry.getArguments().getString("tlsOrigin"))
    private fun run(origin: String?) {
        assumeNotNull(origin)
        val connection = EngineConnection.shared(InstrumentationRegistry.getInstrumentation().targetContext)
        connection.clearSession(true)
        val web = StartupTest()
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            fun waitFor(condition: String) {
                val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(45)
                while (System.nanoTime() < deadline) {
                    if (web.evaluate(scenario, condition) == "true") return
                    Thread.sleep(100)
                }
                fail("DJ condition failed: $condition; state=" + web.evaluate(scenario, "JSON.stringify(window.__dj)"))
            }
            fun command(fields: String) {
                web.evaluate(scenario, "window.__done=false;window.__failure=null;Capacitor.Plugins.SoundsiblePlayback.state().then(s=>Capacitor.Plugins.SoundsiblePlayback.command({...s,$fields})).then(()=>Capacitor.Plugins.SoundsiblePlayback.state()).then(s=>{window.__dj=s;window.__done=true}).catch(e=>window.__failure=e.code+':'+e.message)")
                waitFor("!!(window.__done || window.__failure)")
                assertEquals("Command rejected: " + web.evaluate(scenario, "window.__failure"), "true", web.evaluate(scenario, "window.__done===true"))
            }
            val ui = SharedUi(scenario)
            ui.signIn(origin)
            connection.client.newCall(okhttp3.Request.Builder().url(origin + "/__fixture/loudness-facts").header("X-Android-Fixture", "isolated")
                .post("{\"album\":true,\"firstFrequency\":440,\"firstDuration\":20,\"secondFrequency\":880,\"secondRate\":48000,\"secondChannels\":2}".toRequestBody("application/json".toMediaType())).build()).execute().use { assertEquals(200, it.code) }
            try {
                web.evaluate(scenario, "window.__djTimer=setInterval(()=>Capacitor.Plugins.SoundsiblePlayback.state().then(s=>window.__dj=s),100)")
                waitFor("window.__dj?.ready")
                ui.settings("library"); ui.tap("Reload")
                ui.go("/songs"); ui.reveal("member louder PCM song")
                fun menu(title: String, action: String) { ui.go("/songs"); ui.rowMenu(title); ui.choose(action) }
                fun routeRow(key: String) = "document.querySelector('[data-player-surface-open] [data-drag-row='+CSS.escape($key)+']')"
                command("action:'queue',index:0,tracks:[{source:'local',id:'member-pcm-soft',title:'member softer PCM song',artist:'member artist',duration:20}]")
                waitFor("window.__dj.playing")
                command("action:'pause'")
                waitFor("!window.__dj.playWhenReady")
                // Pause snapshots can retain Media3's pre-acknowledgement estimate until the next
                // session event. Establish an explicit nonzero paused seek before testing context edits.
                // A seek discontinuity also gives the service and controllers an authoritative anchor.
                command("action:'seek',positionMs:3000")
                waitFor("!window.__dj.playWhenReady && Math.abs(window.__dj.positionMs-3000)<=5")
                val key = web.evaluate(scenario, "window.__dj.items[window.__dj.index].key")
                // Confirm the seek through an independent controller, not the command sender's estimate.
                val instrumentation = InstrumentationRegistry.getInstrumentation()
                val fresh = java.util.concurrent.atomic.AtomicReference<com.google.common.util.concurrent.ListenableFuture<androidx.media3.session.MediaController>>()
                instrumentation.runOnMainSync {
                    fresh.set(androidx.media3.session.MediaController.Builder(instrumentation.targetContext,
                        androidx.media3.session.SessionToken(instrumentation.targetContext,
                            android.content.ComponentName(instrumentation.targetContext, PlaybackService::class.java))).buildAsync())
                }
                val confirmed = fresh.get().get(15, TimeUnit.SECONDS)
                var position = 0.0
                try {
                    instrumentation.runOnMainSync {
                        assertFalse("Service has not paused", confirmed.playWhenReady)
                        position = confirmed.currentPosition.toDouble()
                        assertEquals("Service has not applied the paused seek", 3000.0, position, 5.0)
                    }
                } finally { instrumentation.runOnMainSync { confirmed.release() } }
                waitFor("!window.__dj.playWhenReady && Math.abs(window.__dj.positionMs-$position)<=150")
                fun retained() {
                    assertEquals(key, web.evaluate(scenario, "window.__dj.items[window.__dj.index].key"))
                    assertEquals("false", web.evaluate(scenario, "window.__dj.playWhenReady"))
                    assertEquals(position, web.evaluate(scenario, "window.__dj.positionMs").toDouble(), 150.0)
                }
                // A session that keeps the paused song and plans on from another one.
                command("action:'djContext',tracks:[{source:'local',id:'member-pcm-loud',title:'member louder PCM song',artist:'member artist',duration:20}],key:window.__dj.items[window.__dj.index].key")
                waitFor("window.__dj.dj?.active && window.__dj.items[1]?.id==='member-pcm-loud'")
                retained()
                val lead = web.evaluate(scenario, "window.__dj.items[1].key")
                command("action:'djRequest',tracks:[{source:'local',id:'member-pcm-soft',title:'Listener request',artist:'member artist',duration:20}]")
                waitFor("window.__dj.items.some(i=>i.title==='Listener request') && ['ready','degraded'].includes(window.__dj.dj.phase)")
                val request = web.evaluate(scenario, "window.__dj.items.find(i=>i.title==='Listener request').key")
                command("action:'djRequest',tracks:[{source:'local',id:'member-pcm-soft',title:'Collection request one',artist:'member artist',duration:20},{source:'local',id:'member-pcm-loud',title:'Collection request two',artist:'member artist',duration:20}]")
                waitFor("window.__dj.items.filter(i=>i.title.startsWith('Collection request')).length===2 && window.__dj.dj.editOutcome==='placed'")
                retained()
                // All two fixture recordings are already queued: a settings replan may exhaust,
                // but it must keep both grouped requests.
                command("action:'djSettings'")
                waitFor("['ready','degraded','exhausted'].includes(window.__dj.dj.phase)")
                assertEquals("Settings replans dropped collection requests", "true", web.evaluate(scenario, "window.__dj.items.filter(i=>i.title.startsWith('Collection request')).length===2"))
                // Groups travel in the same autoRoute contract used by web/native handoffs.
                waitFor("['ready','degraded','exhausted'].includes(window.__dj.dj.phase)")
                // A shell context edit retains the transport and individual requests.
                command("action:'djContext',tracks:[{source:'local',id:'member-pcm-soft',title:'member softer PCM song',artist:'member artist',duration:20}],key:window.__dj.items[window.__dj.index].key")
                waitFor("window.__dj.dj.sources.length===1 && window.__dj.dj.sources[0].tracks[0].id==='member-pcm-soft' && !window.__dj.items.some(i=>i.key===" + lead + ")")
                retained()
                assertEquals("true", web.evaluate(scenario, "window.__dj.items.some(i=>i.key===" + request + ")"))
                assertEquals("Collection requests survived a context change", "false", web.evaluate(scenario, "window.__dj.items.some(i=>i.title.startsWith('Collection request'))"))
                command("action:'djRequest',tracks:[{source:'local',id:'member-pcm-soft',title:'Collection replacement one',artist:'member artist',duration:20},{source:'local',id:'member-pcm-loud',title:'Collection replacement two',artist:'member artist',duration:20}]")
                waitFor("window.__dj.items.filter(i=>i.title.startsWith('Collection replacement')).length===2 && window.__dj.dj.editOutcome==='placed'")
                command("action:'djSettings',resetRequestGroups:true,sources:window.__dj.dj.sources")
                waitFor("['ready','degraded','exhausted'].includes(window.__dj.dj.phase) && !window.__dj.items.some(i=>i.title.startsWith('Collection replacement'))")
                retained()
                assertEquals("true", web.evaluate(scenario, "window.__dj.items.some(i=>i.key===" + request + ")"))
                val revision = web.evaluate(scenario, "window.__dj.dj.editRevision")
                command("action:'djSettings',sources:[...window.__dj.dj.sources,{id:'loud-source',label:'member louder PCM song',activation:2,tracks:[{id:'member-pcm-loud',title:'member louder PCM song',artist:'member artist',duration:20}]}]")
                waitFor("window.__dj.dj.sources.length===2")
                retained()
                assertEquals(revision, web.evaluate(scenario, "window.__dj.dj.editRevision"))
                assertEquals("true", web.evaluate(scenario, "window.__dj.items.some(i=>i.key===" + request + ")"))
                waitFor("['ready','degraded','exhausted'].includes(window.__dj.dj.phase)")
                ui.openPlayer(); ui.tapInPlayer("Route")
                waitFor("!!" + routeRow(request))
                web.evaluate(scenario, routeRow(request) + ".querySelector('[data-row-menu]').click()")
                waitFor("!!__ui.item('Add to playlist')")
                ui.choose("Remove from route")
                waitFor("!window.__dj.items.some(i=>i.key===" + request + ")")
                retained()
                command("action:'append',tracks:Array.from({length:20},(_,i)=>({source:'local',id:'member-pcm-soft',title:'Future '+i,artist:'member artist',duration:20}))")
                waitFor("window.__dj.items.length>=21")
                web.evaluate(scenario, "window.__fixedTarget=window.__dj.items[18].key;window.__fixedSong=window.__dj.items[1].id;window.__fixedBefore=window.__dj.items.map(i=>i.key);window.__fixedRevision=window.__dj.dj.editRevision")
                // The shared route places a song by carrying it to a seam, which sends this request.
                command("action:'djRequest',tracks:[{source:'local',id:window.__fixedSong,title:'Placed again',artist:'member artist',duration:20}],beforeKey:window.__fixedTarget")
                waitFor("window.__dj.dj.editRevision>window.__fixedRevision && window.__dj.dj.editOutcome==='placed'")
                assertEquals("true", web.evaluate(scenario, "(()=>{let target=window.__dj.items.findIndex(i=>i.key===window.__fixedTarget);let placed=window.__dj.items[target-1];return target>0 && placed.id===window.__fixedSong && !window.__fixedBefore.includes(placed.key)})()"))
                retained()
                web.evaluate(scenario, "window.__fixedRequest=window.__dj.items[window.__dj.items.findIndex(i=>i.key===window.__fixedTarget)-1].key")
                // The session's sources sit under the route.
                val sourceRemoval = "Array.from(document.querySelectorAll('[data-player-surface-open] button[aria-label^=\"Remove the \"][aria-label$=\" source\"]')).filter(b=>__ui.visible(b))"
                if (!ui.check("$sourceRemoval.length")) ui.tapInPlayer("Route")
                waitFor("$sourceRemoval.some(b=>b.getAttribute('aria-label')==='Remove the member louder PCM song source')")
                web.evaluate(scenario, "$sourceRemoval.find(b=>b.getAttribute('aria-label')==='Remove the member louder PCM song source').click()")
                // The last source is not offered for removal.
                waitFor("window.__dj.dj.sources.length===1 && $sourceRemoval.length===0")
                assertEquals("true", web.evaluate(scenario, "window.__dj.items.some(i=>i.key===window.__fixedRequest)"))
                retained()
                // A real library click now owns a fresh native DJ programme,
                // even while the old programme was paused with requests.
                ui.closePlayer()
                web.evaluate(scenario, "window.__oldProgram=window.__dj.programToken;window.__oldKeys=window.__dj.items.map(i=>i.key)")
                ui.go("/songs"); ui.playRow("member louder PCM song")
                waitFor("window.__dj.dj?.active && window.__dj.id==='member-pcm-loud' && window.__dj.playing && window.__dj.playWhenReady && window.__dj.programToken!==window.__oldProgram")
                waitFor("window.__dj.dj.sources.length===1 && window.__dj.dj.sources[0].tracks[0].id==='member-pcm-loud'")
                assertEquals("Old route occurrences survived external selection", "false", web.evaluate(scenario, "window.__dj.items.some(i=>window.__oldKeys.includes(i.key))"))
                assertTrue("External selection retained the old seek", web.evaluate(scenario, "window.__dj.positionMs").toDouble() < 3000)
                // As on the web, a song's "Start DJ" opens a session that starts from it.
                menu("member softer PCM song", "Start DJ from this song")
                waitFor("window.__dj.dj?.active && window.__dj.id==='member-pcm-soft' && window.__dj.playWhenReady")
            } finally {
                web.evaluate(scenario, "clearInterval(window.__djTimer)")
                val generation = connection.generation
                for (id in listOf("member-pcm-soft", "member-pcm-loud")) connection.execute("/api/library/tracks/$id", "DELETE", null, emptyMap(), generation, "context-cleanup-$id", 15000).close()
                connection.clearSession(true)
            }
        }
    }
}
