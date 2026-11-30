package com.soundsible.android

import androidx.test.core.app.ActivityScenario
import androidx.test.platform.app.InstrumentationRegistry
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.TimeUnit

/** Country and charts through the real native WebView/HTTP bridge; transport is unchanged. */
class PodcastCountryTest {
    @Test fun countryChartsAndSettings() {
        val origin = InstrumentationRegistry.getArguments().getString("fixtureOrigin")!!
        val connection = EngineConnection.shared(InstrumentationRegistry.getInstrumentation().targetContext)
        connection.clearSession(true)
        val epoch = connection.configure(origin)
        fun core(path: String, method: String = "GET", body: JSONObject? = null): JSONObject = connection.execute(path, method,
            body?.toString()?.toRequestBody("application/json".toMediaType()), emptyMap(), epoch, "country-${java.util.UUID.randomUUID()}", 20000).use {
                val text = it.body?.string().orEmpty(); check(it.isSuccessful) { "$path ${it.code}: $text" }; JSONObject(text)
            }
        core("/api/auth/login", "POST", JSONObject().put("username", "member").put("password", "android-test"))
        core("/api/discovery/settings", "PATCH", JSONObject().put("podcast_country", "es"))
        try {
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                val ui = SharedUi(scenario)
                ui.awaitPlayer()
                ui.eval("localStorage.setItem('lang','en')"); scenario.recreate()
                ui.awaitPlayer()
                ui.go("/podcasts")
                val picker = "select[aria-label=\"Country for discovering podcasts\"]"
                ui.waitFor("document.querySelector('$picker')?.value==='es'&&document.body.innerText.includes('Popular episodes in Spain')&&document.body.innerText.includes('fixture ranked episode')", 45)
                ui.select(picker, "us")
                ui.waitFor("document.body.innerText.includes('Popular podcasts in United States')", 45)
                assertEquals("\"us\"", ui.eval("document.querySelector('$picker').value"))
                assertEquals("us", core("/api/discovery/settings").getString("podcast_country"))
                val resolved = core("/api/discovery/podcasts/episode?show_id=900003&episode_id=900004&country=us")
                assertEquals("directory-episode-guid", resolved.getJSONObject("episode").getString("guid"))
                ui.settings("playback")
                val setting = "select[aria-label=\"Country for discovering podcasts\"]"
                ui.waitFor("document.querySelector('$setting')?.value==='us'")
                ui.select(setting, "es")
                ui.waitFor("document.querySelector('$setting')?.value==='es'")
                val until = System.nanoTime() + TimeUnit.SECONDS.toNanos(15)
                while (core("/api/discovery/settings").getString("podcast_country") != "es") { check(System.nanoTime() < until); Thread.sleep(100) }
            }
        } finally { connection.clearSession(true) }
    }
}
