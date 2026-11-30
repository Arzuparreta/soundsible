package com.soundsible.android
import androidx.test.core.app.ActivityScenario
import androidx.test.platform.app.InstrumentationRegistry
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.TimeUnit
/** Recommended shows from the real engine: "not interested" is recorded, subscribing moves the show to your shows. HTTP only (no transport change). */
class PodcastTopTest {
    @Test fun httpPodcastTop() {
        val origin = InstrumentationRegistry.getArguments().getString("fixtureOrigin")!!
        val connection = EngineConnection.shared(InstrumentationRegistry.getInstrumentation().targetContext)
        connection.clearSession(true); val epoch = connection.configure(origin)
        fun core(path: String, method: String = "GET", body: JSONObject? = null): JSONObject = connection.execute(path, method,
            body?.toString()?.toRequestBody("application/json".toMediaType()), emptyMap(), epoch, "podcast-top-${java.util.UUID.randomUUID()}", 20000).use {
                val text = it.body?.string().orEmpty(); check(it.isSuccessful) { "$path ${it.code}: $text" }; if (text.isBlank()) JSONObject() else JSONObject(text)
            }
        fun subscription(): JSONObject? { val rows = core("/api/library").optJSONArray("podcast_subscriptions") ?: return null
            return (0 until rows.length()).map(rows::getJSONObject).firstOrNull { it.optString("rss_url").endsWith("/directory/feed.xml") } }
        fun unsubscribe() { subscription()?.let { core("/api/podcasts/subscriptions/" + it.getString("id"), "DELETE") } }
        core("/api/auth/login", "POST", JSONObject().put("username", "member").put("password", "android-test"))
        unsubscribe()
        try {
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                val ui = SharedUi(scenario)
                // The recommended show's card; a held press opens its menu (contextmenu in a WebView).
                val topCard = "Array.from(document.querySelectorAll('[data-app-outlet] a[href]')).find(a=>__ui.visible(a)&&a.textContent.includes('fixture top podcast'))"
                ui.awaitPlayer()
                ui.eval("localStorage.setItem('lang','en')"); scenario.recreate()
                ui.awaitPlayer()
                ui.go("/podcasts")
                ui.waitFor(topCard, 45)

                // A chart show offers subscribing from its held menu: confirmed by Core, then shown
                // under your shows. Charts are not recommendations, so
                // there is no "Not interested" to give, as on the web.
                ui.eval("$topCard.dispatchEvent(new MouseEvent('contextmenu',{bubbles:true,cancelable:true}))")
                ui.waitFor("__ui.item('Subscribe')&&!__ui.item('Not interested')")
                ui.choose("Subscribe")
                val until = System.nanoTime() + TimeUnit.SECONDS.toNanos(20)
                while (subscription() == null && System.nanoTime() < until) Thread.sleep(200)
                assertNotNull("Core never stored the subscription", subscription())
                ui.waitFor("(()=>{const text=document.querySelector('[data-app-outlet]').innerText;const yours=text.slice(text.indexOf('Your shows'),text.indexOf('Popular podcasts'));return yours.includes('fixture top podcast')})()")
            }
        } finally { runCatching { unsubscribe() }; connection.clearSession(true) }
    }
}
