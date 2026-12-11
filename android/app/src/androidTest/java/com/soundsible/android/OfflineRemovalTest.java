package com.soundsible.android;

import static org.junit.Assert.*;
import static org.junit.Assume.assumeNotNull;
import androidx.test.core.app.ActivityScenario;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.concurrent.TimeUnit;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;

/** Actual private filesystem refusal must keep a recoverable, unavailable copy in the manager. */
@RunWith(AndroidJUnit4.class)
public class OfflineRemovalTest {
    private static final String MANAGER = "document.querySelector('[data-testid=android-offline-manager]')";
    @Test public void httpRemovalFailureRecovery() throws Exception { run(InstrumentationRegistry.getArguments().getString("fixtureOrigin")); }
    @Test public void tlsRemovalFailureRecovery() throws Exception { run(InstrumentationRegistry.getArguments().getString("tlsOrigin")); }
    private void run(String origin) throws Exception {
        assumeNotNull(origin);
        var context = InstrumentationRegistry.getInstrumentation().getTargetContext();
        var connection = EngineConnection.shared(context); connection.clearSession(true);
        File partial = null, held = null;
        try (var scenario = ActivityScenario.launch(MainActivity.class)) {
            SharedUi ui = new SharedUi(scenario);
            ui.signIn(origin);
            ui.eval("window.__removalErrors=[];window.addEventListener('error',e=>window.__removalErrors.push(e.message));window.addEventListener('unhandledrejection',e=>window.__removalErrors.push(String(e.reason)))");
            String cookie = connection.cookieHeader(connection.getGeneration()); assertNotNull(cookie);
            ui.go("/songs"); ui.rowMenu("member private song"); ui.choose("Available offline");
            var store = OfflineStore.shared(context); long generation = connection.getGeneration();
            long until = System.nanoTime() + TimeUnit.SECONDS.toNanos(40);
            File audio;
            while ((audio = store.local("member-track", generation)) == null) { assertTrue("Copy must be ready before injecting a real deletion refusal", System.nanoTime() < until); Thread.sleep(100); }
            String membership = store.state(generation).getJSONObject("playlists").getJSONArray("member playlist").toString();
            assertEquals("[\"member-track\",\"member-track\"]", membership);
            partial = new File(audio.getParentFile(), audio.getName().replace(".audio", ".part"));
            held = new File(partial, "held");
            // The copy reads as ready before the download's finally deletes its
            // own .part path, so a directory made here at once can be removed
            // under the write. Plant it until it survives that cleanup.
            until = System.nanoTime() + TimeUnit.SECONDS.toNanos(10);
            while (true) {
                assertTrue("Could not plant the held file", System.nanoTime() < until);
                try {
                    if (!partial.isDirectory()) assertTrue(partial.mkdir());
                    Files.write(held.toPath(), "synthetic held file".getBytes(StandardCharsets.UTF_8));
                } catch (java.nio.file.NoSuchFileException removed) {
                    continue;
                }
                Thread.sleep(500);
                if (held.exists()) break;
            }
            ui.settings("devices"); ui.tap("Manage offline music");
            ui.waitFor(MANAGER);
            ui.tap("Remove from this device");
            ui.waitFor(MANAGER + "?.textContent.includes('Could not remove the copy. Try again.')", 40);
            assertEquals("A local deletion refusal must not mark the reachable station offline", "false", ui.eval("document.body.innerText.includes(\"Couldn't reach your station\")"));
            var item = store.state(generation).getJSONArray("items").getJSONObject(0);
            assertEquals("error", item.getString("state")); assertEquals("storage", item.getString("error"));
            assertNull(store.local("member-track", generation)); assertFalse(audio.exists()); assertTrue(held.exists());
            assertEquals("false", ui.eval("Array.from(" + MANAGER + ".querySelectorAll('button')).some(b=>__ui.text(b)==='Retry')"));
            assertTrue(held.delete()); assertTrue(partial.delete());
            ui.tap("Remove from this device");
            ui.waitFor(MANAGER + "?.textContent.includes('No songs prepared yet.')", 40);
            assertEquals(0, store.state(generation).getJSONArray("items").length());
            assertEquals("Item identity may equal the initial source ID; removing bytes must not remove either occurrence",
                membership, store.state(generation).getJSONObject("playlists").getJSONArray("member playlist").toString());
            assertTrue("Removing a copy must preserve the account", cookie.equals(connection.cookieHeader(generation)));
            try (var response = connection.getClient().newCall(new okhttp3.Request.Builder().url(origin + "/api/static/stream/member-track").header("Cookie", cookie).header("Range", "bytes=0-31").build()).execute()) {
                assertEquals("Removing a copy must preserve the engine file", 206, response.code()); assertEquals(32, response.body().bytes().length);
            }
            // A local deletion refusal never took the connected library away: its saved stream is still listed.
            // The station may offer to resume another device's session independently
            // of the offline manager. Only this panel needs to close.
            ui.eval("document.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true}))");
            ui.waitFor("!__ui.visible(" + MANAGER + ")");
            ui.go("/songs"); ui.reveal("member saved song");
            assertEquals("false", ui.eval("Array.from(document.querySelectorAll('audio')).some(a=>!a.paused)"));
        } finally {
            if (held != null) held.delete(); if (partial != null) partial.delete();
            connection.clearSession(true);
        }
    }
}
