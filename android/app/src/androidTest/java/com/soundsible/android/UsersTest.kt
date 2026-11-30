package com.soundsible.android

import androidx.test.core.app.ActivityScenario
import androidx.test.platform.app.InstrumentationRegistry
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.TimeUnit

/** Shared People panel uses native account and transport; member never gains administration. */
class UsersTest {
    @Test fun httpPeople() = run(InstrumentationRegistry.getArguments().getString("fixtureOrigin")!!)
    @Test fun tlsPeople() = run(InstrumentationRegistry.getArguments().getString("tlsOrigin")!!)
    private fun run(origin: String) {
        val connection = EngineConnection.shared(InstrumentationRegistry.getInstrumentation().targetContext)
        connection.clearSession(true); connection.configure(origin)
        fun core(path: String, method: String = "GET", body: JSONObject? = null): JSONObject = connection.execute(path, method,
            body?.toString()?.toRequestBody("application/json".toMediaType()), emptyMap(), connection.generation, "native-people", 15000).use {
                val text = it.body?.string().orEmpty(); check(it.isSuccessful) { "$path ${it.code}: $text" }; if (text.isBlank()) JSONObject() else JSONObject(text)
            }
        core("/api/auth/login", "POST", JSONObject().put("username", "owner").put("password", "android-test"))
        val username = "managed_" + java.util.UUID.randomUUID().toString().take(8)
        var addedId: String? = null
        try {
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                val ui = SharedUi(scenario)
                ui.awaitPlayer()
                ui.eval("localStorage.setItem('lang','en')"); scenario.recreate()
                ui.awaitPlayer()
                ui.settings("users")
                val panel = "document.querySelector('[data-app-outlet]')"
                ui.waitFor("$panel.innerText.includes('@member')")
                ui.tap("Create invite link")
                ui.waitFor("$panel.querySelector('input[readonly]')")
                val link = org.json.JSONTokener(ui.eval("$panel.querySelector('input[readonly]').value")).nextValue() as String
                assertTrue(link.contains("/player/#/invite/")); assertFalse(link.contains("android-test"))
                val invites = core("/api/invites").getJSONArray("invites"); assertTrue(invites.length() > 0)
                ui.eval("(()=>{__ui.type('#new-username',${JSONObject.quote(username)});__ui.type('#new-display-name','Managed Android');const user=document.getElementById('new-username');for(const field of user.form.querySelectorAll('input[autocomplete=new-password]')){field.id||(field.id='p'+Math.random().toString(36).slice(2));__ui.type('#'+field.id,'android-test');}user.form.requestSubmit()})()")
                ui.waitFor("$panel.innerText.includes('@$username')")
                val users = core("/api/users").getJSONArray("users")
                val added = (0 until users.length()).map { users.getJSONObject(it) }.single { it.getString("username") == username }
                addedId = added.getString("id"); assertEquals("member", added.getString("role"))
                val row = "Array.from($panel.querySelectorAll('li')).find(e=>e.textContent.includes('@$username'))"
                ui.eval("Array.from($row.querySelectorAll('button')).find(b=>__ui.text(b)==='Disable').click()")
                ui.waitFor("$row.innerText.includes('Enable')")
                val disabled = core("/api/users").getJSONArray("users")
                assertTrue((0 until disabled.length()).map { disabled.getJSONObject(it) }.single { it.getString("id") == addedId }.getBoolean("disabled"))
                connection.clearSession(false); connection.configure(origin)
                core("/api/auth/login", "POST", JSONObject().put("username", "member").put("password", "android-test"))
                scenario.recreate()
                ui.awaitPlayer()
                ui.go("/settings")
                ui.waitFor("__ui.prefixed('Account')")
                // A member manages no people: the section is not offered.
                assertEquals("false", ui.eval("!!__ui.prefixed('People')"))
                connection.execute("/api/users", "GET", null, emptyMap(), connection.generation, "member-denied", 15000).use { assertEquals(403, it.code) }
            }
        } finally {
            runCatching {
                core("/api/auth/login", "POST", JSONObject().put("username", "owner").put("password", "android-test"))
                addedId?.let { core("/api/users/$it", "DELETE") }
            }
            connection.clearSession(true)
        }
    }
}
