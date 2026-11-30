package com.soundsible.android;

import static org.junit.Assert.*;

import android.webkit.WebView;
import androidx.test.core.app.ActivityScenario;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.json.JSONObject;

/** Exercises the actual packaged Solid assets and native App.getInfo plugin. */
@RunWith(AndroidJUnit4.class)
public class StartupTest {
    public String evaluate(ActivityScenario<MainActivity> scenario, String script) throws Exception {
        CountDownLatch done = new CountDownLatch(1);
        AtomicReference<String> value = new AtomicReference<>();
        scenario.onActivity(activity -> {
            WebView web = activity.getBridge().getWebView();
            web.evaluateJavascript(script, result -> { value.set(result); done.countDown(); });
        });
        assertTrue("WebView did not answer", done.await(5, TimeUnit.SECONDS));
        return value.get();
    }

    public void awaitReady(ActivityScenario<MainActivity> scenario) throws Exception {
        long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(30);
        while (System.nanoTime() < deadline) {
            if ("true".equals(evaluate(scenario,
                "!!document.querySelector('[data-testid=android-unconfigured]') && " +
                "!document.documentElement.hasAttribute('data-booting')"))) return;
            Thread.sleep(200);
        }
        fail("Packaged Android startup did not complete: " + evaluate(scenario, "document.body.innerText"));
    }

    /**
     * A packaged font is reported loaded only once its request has finished, and
     * startup never waits for that: the first frame appears without it and the
     * browser swaps the face in afterwards. Sampling the check once right after
     * awaitReady therefore raced the request and failed releases at random.
     * Missing fonts still fail here, after the deadline, with their real status.
     */
    public void awaitFont(ActivityScenario<MainActivity> scenario, String font) throws Exception {
        String check = "document.fonts.check('" + font + "')";
        long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(15);
        while (System.nanoTime() < deadline) {
            if ("true".equals(evaluate(scenario, check))) return;
            Thread.sleep(100);
        }
        fail("Packaged font not loaded: " + font + ": " + evaluate(scenario,
            "Array.from(document.fonts).map(f => f.family + ' ' + f.weight + ' ' + f.status).join(', ')"));
    }

    /** The fixture library's songs, by their stable ids. */
    private static final java.util.Map<String, String> FIXTURE_TITLES = java.util.Map.of(
        "member-track", "member private song", "owner-track", "owner private song", "B1111111111", "member saved song");

    /** Bounded rows must be reached by scrolling, not assumed to exist offscreen. */
    public void revealLibraryTrack(ActivityScenario<MainActivity> scenario, String id) throws Exception {
        String title = FIXTURE_TITLES.get(id);
        assertNotNull("No fixture title for " + id, title);
        revealLibraryTitle(scenario, title);
    }

    /** The song row on the list being shown; from Home, on Songs. */
    public void revealLibraryTitle(ActivityScenario<MainActivity> scenario, String title) throws Exception {
        SharedUi ui = new SharedUi(scenario);
        ui.awaitPlayer();
        if (ui.check("location.hash===''||location.hash==='#/'")) ui.go("/songs");
        ui.reveal(title);
    }

    @Test public void packagedStartupAndOfflineReopen() throws Exception {
        try (ActivityScenario<MainActivity> scenario = ActivityScenario.launch(MainActivity.class)) {
            awaitReady(scenario);
            String version = InstrumentationRegistry.getArguments().getString("expectedVersion");
            assertNotNull(version);
            assertEquals("\"" + version + "\"", evaluate(scenario, "document.getElementById('app').dataset.nativeVersion"));
            assertEquals("\"" + BuildConfig.APPLICATION_ID + "\"", evaluate(scenario, "document.getElementById('app').dataset.nativeApplication"));
            assertEquals("\"" + BuildConfig.SOURCE_REVISION + "\"", evaluate(scenario, "document.getElementById('app').dataset.nativeRevision"));
            assertEquals("false", evaluate(scenario, "performance.getEntriesByType('resource').some(e => /\\/api\\/|\\/socket.io\\//.test(e.name))"));
            assertEquals("false", evaluate(scenario, "!!navigator.serviceWorker?.controller"));
            evaluate(scenario, "localStorage.setItem('lang', 'es'); localStorage.setItem('theme', 'dark')");
            // Actual reload re-fetches locale/font chunks from packaged assets;
            // the smoke runner disables emulator connectivity before this test.
            scenario.recreate();
            awaitReady(scenario);
            assertEquals("\"es\"", evaluate(scenario, "document.documentElement.lang"));
            assertEquals("\"dark\"", evaluate(scenario, "document.documentElement.dataset.theme"));
            assertEquals("\"Conecta tu Soundsible\"", evaluate(scenario, "document.querySelector('[data-testid=android-unconfigured] h1').textContent"));
            assertEquals("false", evaluate(scenario, "Array.from(document.images).some(i => !i.complete || !i.naturalWidth)"));
            awaitFont(scenario, "16px \"Plus Jakarta Sans\"");
        }
    }
}
