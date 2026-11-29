package com.soundsible.android

import androidx.test.core.app.ActivityScenario
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONObject
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.TimeUnit

/** Actual Solid UI -> Capacitor -> service-owned authenticated native Live host. */
class LiveUiTest {
    @Test fun httpHostUi() = run(InstrumentationRegistry.getArguments().getString("fixtureOrigin")!!)
    @Test fun tlsHostUi() = run(InstrumentationRegistry.getArguments().getString("tlsOrigin")!!)
    @androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])
    private fun run(origin: String) {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val connection = EngineConnection.shared(instrumentation.targetContext)
        val captured = java.util.concurrent.atomic.AtomicReference<android.content.Intent>()
        val monitor = object : android.app.Instrumentation.ActivityMonitor() {
            override fun onStartActivity(intent: android.content.Intent): android.app.Instrumentation.ActivityResult? {
                if (intent.action != android.content.Intent.ACTION_CHOOSER) return null
                captured.set(intent)
                return android.app.Instrumentation.ActivityResult(android.app.Activity.RESULT_CANCELED, null)
            }
        }
        instrumentation.addMonitor(monitor)
        connection.clearSession(true)
        val web = StartupTest()
        var publisher: LivePeer? = null
        var roomId: String? = null
        var hostedRoomId: String? = null
        val received = java.util.concurrent.atomic.AtomicReference(0.0)
        val sink = org.webrtc.AudioTrackSink { data, bits, _, _, frames, _ ->
            if (bits == 16 && frames > 0) {
                val view = data.asReadOnlyBuffer().order(java.nio.ByteOrder.LITTLE_ENDIAN)
                var square = 0.0; var count = 0
                while (view.remaining() >= 2) { val value = view.short.toDouble(); square += value * value; count++ }
                if (count > 0) received.set(kotlin.math.sqrt(square / count))
            }
        }
        try {
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                fun waitFor(condition: String) {
                    val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(30)
                    while (System.nanoTime() < deadline) {
                        if (web.evaluate(scenario, condition) == "true") return
                        Thread.sleep(100)
                    }
                    fail("Live UI condition: $condition; " + web.evaluate(scenario, "document.body.innerText"))
                }
                val ui = SharedUi(scenario)
                val host = "document.querySelector('[data-live-host]')"
                fun rename(title: String) {
                    ui.eval("Array.from($host.querySelectorAll('button')).find(b=>__ui.text(b)==='Rename').click()")
                    ui.waitFor("document.querySelector('#live-room-name')")
                    ui.eval("__ui.type('#live-room-name',${JSONObject.quote(title)});document.querySelector('#live-room-name').form.requestSubmit()")
                    ui.waitFor("$host?.querySelector('h2')?.textContent===${JSONObject.quote(title)}")
                }
                fun chat(message: String) {
                    val field = "input[placeholder=\"Write a message\"]"
                    ui.waitFor("document.querySelector('$field')")
                    ui.eval("__ui.type('$field',${JSONObject.quote(message)})")
                    waitFor("!document.querySelector('$field').form.querySelector('button').disabled")
                    ui.eval("document.querySelector('$field').form.requestSubmit()")
                    waitFor("document.querySelector('[data-live-page]').innerText.includes(${JSONObject.quote(message)})")
                }
                ui.signIn(origin)
                ui.go("/songs"); ui.playRow("member private song")
                ui.go("/live")
                ui.waitFor("__ui.control('Go live') && !__ui.control('Go live').disabled")
                ui.tap("Go live")
                ui.waitFor("__ui.control('End session')", 30)
                waitFor("$host?.innerText.toLowerCase().includes('on air')===true")
                waitFor("(Capacitor.Plugins.SoundsiblePlayback.liveState().then(s=>window.__hostReady=s),window.__hostReady?.host?.connected===true)")
                rename("UI native room")
                waitFor("Array.from(document.querySelectorAll('[data-live-card] strong')).some(e=>e.textContent==='UI native room')")
                web.evaluate(scenario, "Capacitor.Plugins.SoundsiblePlayback.liveState().then(s=>window.__liveState=s)")
                waitFor("!!window.__liveState?.host?.connected")
                hostedRoomId = org.json.JSONTokener(web.evaluate(scenario, "window.__liveState.host.session.id")).nextValue() as String
                waitFor("Array.from(document.querySelectorAll('[data-live-page] img')).some(i=>i.naturalWidth>0)")
                ui.tap("Share room")
                val shareDeadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
                while (captured.get() == null && System.nanoTime() < shareDeadline) Thread.sleep(50)
                assertNotNull("Live share did not open system chooser", captured.get())
                @Suppress("DEPRECATION")
                val send = captured.get()!!.getParcelableExtra<android.content.Intent>(android.content.Intent.EXTRA_INTENT)!!
                assertEquals(android.content.Intent.ACTION_SEND, send.action)
                val shared = send.getStringExtra(android.content.Intent.EXTRA_TEXT)!!
                val publicUrl = android.net.Uri.parse(shared.substringAfter('\n'))
                assertEquals(hostedRoomId, publicUrl.getQueryParameter("session"))
                assertTrue(publicUrl.path!!.endsWith("/live/")); assertFalse(shared.contains(origin))
                assertFalse(shared.contains("publish_token")); assertFalse(shared.contains("host_token"))
                waitFor("!!__ui.control('Share room') && !__ui.control('Share room').disabled")
                for (url in listOf("https://public.invalid/live/?session=$hostedRoomId&token=private", "https://public.invalid/live/?session=$hostedRoomId&session=other", "https://public.invalid/live/?session=$hostedRoomId#token=private")) {
                    captured.set(null)
                    web.evaluate(scenario, "window.__shareError=null;Capacitor.Plugins.SoundsibleShare.open({generation:window.__liveState.generation,title:'Invalid',text:'Invalid',url:${JSONObject.quote(url)}}).catch(e=>window.__shareError=e.code)")
                    waitFor("!!window.__shareError")
                    assertEquals("\"INVALID_SHARE\"", web.evaluate(scenario, "window.__shareError")); assertNull(captured.get())
                }
                assertEquals("false", web.evaluate(scenario, "JSON.stringify(window.__liveState).includes('publish_token') || JSON.stringify(window.__liveState).includes('host_token')"))
                rename("UI updated title")
                chat("UI chat message")
                ui.tap("End session")
                waitFor("!!__ui.control('Go live') && !__ui.control('Go live').disabled")
                hostedRoomId = null
                val epoch = connection.generation
                val room = connection.execute("/api/community/sessions", "POST",
                    "{\"title\":\"UI listener room\"}".toRequestBody("application/json".toMediaType()), emptyMap(), epoch, "ui-listener-room", 15000).use {
                    assertTrue(it.isSuccessful); JSONObject(it.body!!.string()).getJSONObject("session")
                }
                roomId = room.getString("id")
                var frame = 0L
                val source = org.webrtc.audio.WebRtcAudioRecord.ProgramInput { bytes, rate, channels ->
                    for (offset in bytes.indices step channels * 2) {
                        val value = (6000 * kotlin.math.sin(2 * Math.PI * 440 * frame / rate)).toInt()
                        for (channel in 0 until channels) { bytes[offset + channel * 2] = value.toByte(); bytes[offset + channel * 2 + 1] = (value shr 8).toByte() }
                        frame++
                    }
                }
                publisher = LivePeer(InstrumentationRegistry.getInstrumentation().targetContext, connection,
                    room.getString("whip_url"), room.getString("publish_token"), true, {}, inputFactory = { source })
                publisher.start()
                NativeLivePlayer.decodedObservers.add(sink)
                ui.tap("Refresh")
                val card = "Array.from(document.querySelectorAll('[data-live-card]')).find(c=>c.querySelector('strong')?.textContent==='UI listener room')"
                waitFor("!!$card")
                web.evaluate(scenario, "$card.click()")
                val listen = "document.querySelector('[data-live-listener] button[class*=listen]')"
                // The room's own button: Pause while it plays, "Listen live" to resume.
                waitFor("$listen?.textContent==='Pause' && !$listen.disabled")
                val until = System.nanoTime() + TimeUnit.SECONDS.toNanos(15)
                while (received.get() < 500 && System.nanoTime() < until) Thread.sleep(50)
                assertTrue("UI listener did not decode actual relay PCM", received.get() > 500)
                waitFor("$listen?.textContent==='Pause' && !$listen.disabled")
                web.evaluate(scenario, "$listen.click()")
                waitFor("$listen?.textContent!=='Pause' && !$listen.disabled")
                web.evaluate(scenario, "$listen.click()")
                waitFor("$listen?.textContent==='Pause' && !$listen.disabled")
                chat("UI guest message")
                ui.tap("Back")
                waitFor("!document.querySelector('[data-live-listener]')")
                publisher.close(); publisher = null
                connection.execute("/api/community/sessions/$roomId", "DELETE", null, emptyMap(), epoch, "ui-ended-room", 15000).use { assertTrue(it.isSuccessful) }
                roomId = null
                connection.execute("/api/android-fixture/session-expiry", "POST", "{\"fixture\":\"isolated\",\"seconds\":2}".toRequestBody("application/json".toMediaType()), emptyMap(), epoch, "ui-live-expiry", 15000).use { assertTrue(it.isSuccessful) }
                Thread.sleep(2200)
                ui.tap("Go live")
                waitFor("!!document.querySelector('#login-password') && !document.querySelector('[data-live-page]')")


            }
        } finally {
            instrumentation.removeMonitor(monitor)
            NativeLivePlayer.decodedObservers.remove(sink); publisher?.close()
            roomId?.let { runCatching { connection.execute("/api/community/sessions/$it", "DELETE", null, emptyMap(), connection.generation, "ui-room-cleanup", 15000).close() } }
            hostedRoomId?.let { runCatching { connection.execute("/api/community/sessions/$it", "DELETE", null, emptyMap(), connection.generation, "ui-host-cleanup", 15000).close() } }
            connection.clearSession(true)
        }
    }
}
