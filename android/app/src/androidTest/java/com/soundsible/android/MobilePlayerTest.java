package com.soundsible.android;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.fail;

import androidx.test.core.app.ActivityScenario;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import java.util.concurrent.TimeUnit;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;

/** The packaged web shell drives native playback through its regular controls. */
@RunWith(AndroidJUnit4.class)
public class MobilePlayerTest {
    private final StartupTest web = new StartupTest();

    private void waitFor(ActivityScenario<MainActivity> scenario, String expression) throws Exception {
        long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(20);
        while (System.nanoTime() < deadline) {
            if ("true".equals(web.evaluate(scenario, expression))) return;
            Thread.sleep(100);
        }
        fail(expression + ": " + web.evaluate(scenario, "document.body.innerText"));
    }

    @Test public void sharedLibraryStartsNativePlaybackAndBackClosesPlayer() throws Exception {
        String origin = InstrumentationRegistry.getArguments().getString("fixtureOrigin");
        assertNotNull(origin);
        EngineConnection connection = EngineConnection.shared(InstrumentationRegistry.getInstrumentation().getTargetContext());
        connection.clearSession(true);
        try (ActivityScenario<MainActivity> scenario = ActivityScenario.launch(MainActivity.class)) {
            web.awaitReady(scenario);
            web.evaluate(scenario, "localStorage.setItem('lang','en')");
            scenario.recreate();
            web.awaitReady(scenario);
            web.evaluate(scenario, "const server=document.querySelector('input[type=url]');server.value=" + JSONObject.quote(origin)
                + ";server.dispatchEvent(new Event('input',{bubbles:true}));server.form.requestSubmit()");
            waitFor(scenario, "!!document.querySelector('#login-password')");
            web.evaluate(scenario, "document.querySelector('#login-username').value='member';"
                + "const password=document.querySelector('#login-password');password.value='android-test';password.form.requestSubmit()");

            String songs = "document.querySelector('[data-app-outlet] a[href=\"#/songs\"]')";
            waitFor(scenario, "!!" + songs + " && !!document.querySelector('nav [data-nav-href=\"/search\"]')");
            web.evaluate(scenario, songs + ".click()");
            String row = "Array.from(document.querySelectorAll('[data-library-scroll] [data-row-main]'))"
                + ".find(row=>row.textContent==='member private song')";
            waitFor(scenario, "!!" + row);
            web.evaluate(scenario, "window.__mobilePlayerTimer=setInterval(()=>Capacitor.Plugins.SoundsiblePlayback.state()"
                + ".then(state=>window.__mobilePlayer=state),100)");
            waitFor(scenario, "window.__mobilePlayer?.ready===true");
            web.evaluate(scenario, row + ".click()");

            String mini = "document.querySelector('[data-omni-player]')";
            waitFor(scenario, "window.__mobilePlayer?.playing===true && window.__mobilePlayer.id==='member-track' && !!"
                + mini + ".querySelector('button[aria-label=\"Pause\"]')");
            web.evaluate(scenario, mini + ".querySelector('button[aria-label^=\"NORMAL:\"]').click()");
            waitFor(scenario, "!!document.querySelector('[data-player-surface-open]')");
            scenario.onActivity(activity -> activity.getOnBackPressedDispatcher().onBackPressed());
            waitFor(scenario, "!document.querySelector('[data-player-surface-open]') && location.hash==='#/songs'");
            web.evaluate(scenario, mini + ".querySelector('button[aria-label=\"Pause\"]').click()");
            waitFor(scenario, "window.__mobilePlayer?.playing===false && !!" + mini + ".querySelector('button[aria-label=\"Play\"]')");
            assertEquals("false", web.evaluate(scenario, "Array.from(document.querySelectorAll('audio')).some(audio=>!audio.paused)"));
        } finally {
            connection.clearSession(true);
        }
    }
}
