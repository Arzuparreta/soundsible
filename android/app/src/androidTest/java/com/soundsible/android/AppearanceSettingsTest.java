package com.soundsible.android;

import static org.junit.Assert.*;
import static org.junit.Assume.assumeNotNull;
import androidx.core.view.WindowCompat;
import androidx.test.core.app.ActivityScenario;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;

/** Actual shared controls, native system-bar contrast, activity and offline persistence. */
@RunWith(AndroidJUnit4.class)
public class AppearanceSettingsTest {
    private final StartupTest web = new StartupTest();
    private void waitFor(ActivityScenario<MainActivity> scenario, String condition) throws Exception {
        long until = System.nanoTime() + TimeUnit.SECONDS.toNanos(50);
        while (System.nanoTime() < until) { if ("true".equals(web.evaluate(scenario, condition))) return; Thread.sleep(100); }
        fail(condition + ": " + web.evaluate(scenario, "document.body.innerText"));
    }
    private void observe(ActivityScenario<MainActivity> scenario) throws Exception {
        web.evaluate(scenario, "window.__appearanceTimer=setInterval(()=>Capacitor.Plugins.SoundsiblePlayback.state().then(s=>window.__appearanceState=s),100)");
        waitFor(scenario, "window.__appearanceState?.ready");
    }
    private void command(ActivityScenario<MainActivity> scenario, String fields) throws Exception {
        web.evaluate(scenario, "window.__appearanceDone=false;window.__appearanceError=null;Capacitor.Plugins.SoundsiblePlayback.state().then(s=>Capacitor.Plugins.SoundsiblePlayback.command({...s," + fields + "})).then(()=>window.__appearanceDone=true).catch(e=>window.__appearanceError=e.message)");
        waitFor(scenario, "window.__appearanceDone || !!window.__appearanceError");
        assertEquals("true", web.evaluate(scenario, "window.__appearanceDone"));
    }
    private void open(ActivityScenario<MainActivity> scenario, String section) throws Exception {
        new SharedUi(scenario).settings(section);
    }
    private void bars(ActivityScenario<MainActivity> scenario, boolean light) throws Exception {
        long until = System.nanoTime() + TimeUnit.SECONDS.toNanos(10);
        var matched = new AtomicBoolean();
        var actual = new java.util.concurrent.atomic.AtomicReference<String>();
        int expectedBackground = android.graphics.Color.parseColor(new org.json.JSONArray("[" + web.evaluate(scenario, "document.querySelector('meta[name=theme-color]').content") + "]").getString(0));
        while (System.nanoTime() < until) {
            scenario.onActivity(activity -> {
                var controller = WindowCompat.getInsetsController(activity.getWindow(), activity.getWindow().getDecorView());
                var background = activity.getWindow().getDecorView().getBackground();
                boolean statusLight = controller.isAppearanceLightStatusBars();
                boolean navigationLight = controller.isAppearanceLightNavigationBars();
                Integer color = background instanceof android.graphics.drawable.ColorDrawable
                    ? ((android.graphics.drawable.ColorDrawable) background).getColor() : null;
                matched.set(statusLight == light && navigationLight == light && color != null && color == expectedBackground);
                actual.set("statusLight=" + statusLight + ", navigationLight=" + navigationLight
                    + ", background=" + (color == null ? "unset" : Integer.toHexString(color)));
            });
            if (matched.get()) return;
            Thread.sleep(100);
        }
        fail("Expected light bars=" + light + ", background=" + Integer.toHexString(expectedBackground)
            + "; actual " + actual.get());
    }
    private void theme(ActivityScenario<MainActivity> scenario, String theme) throws Exception {
        waitFor(scenario, "!!document.querySelector('[data-setting=theme] input[value=" + theme + "]')");
        web.evaluate(scenario, "document.querySelector('[data-setting=theme] input[value=" + theme + "]').click()");
        String resolved = theme.equals("system") ? web.evaluate(scenario, "matchMedia('(prefers-color-scheme: dark)').matches?'dark':'light'") : JSONObject.quote(theme);
        waitFor(scenario, "document.documentElement.dataset.theme===" + resolved);
        bars(scenario, resolved.equals("\"light\""));
    }
    private void customMode(ActivityScenario<MainActivity> scenario, String mode, String scheme) throws Exception {
        String option = "document.querySelector('[data-custom-mode] input[value=" + mode + "]')";
        waitFor(scenario, "!!" + option);
        web.evaluate(scenario, option + ".click()");
        waitFor(scenario, option + ".checked&&document.documentElement.dataset.theme===" + JSONObject.quote(scheme));
        bars(scenario, scheme.equals("light"));
    }
    private void custom(ActivityScenario<MainActivity> scenario, String canvas, String mode, String scheme) throws Exception {
        waitFor(scenario, "!!document.querySelector('[data-setting=theme] input[value=custom]')");
        web.evaluate(scenario, "document.querySelector('[data-setting=theme] input[value=custom]').click()");
        customMode(scenario, mode, scheme);
        web.evaluate(scenario, "(()=>{const field=document.querySelector('input[aria-label$=\"(HEX)\"]');field.value="
            + JSONObject.quote(canvas) + ";field.dispatchEvent(new Event('input',{bubbles:true}));"
            + "field.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',bubbles:true}));})()");
        waitFor(scenario, "window.soundsibleAppearance.get().colors.canvas===" + JSONObject.quote(canvas));
        bars(scenario, scheme.equals("light"));
    }
    /**
     * The night mode this app sees, as the operating system would deliver it: a uiMode configuration
     * change that MainActivity handles itself. Only for this app: `cmd uimode night` switched the whole
     * system, so the launcher, keyboard and system UI repainted with the app, and the CI emulator's
     * software renderer crashed during such repaints (see `-gpu` in android-build.yml).
     */
    private void night(int mode) throws Exception {
        if (android.os.Build.VERSION.SDK_INT >= 31) {
            InstrumentationRegistry.getInstrumentation().getTargetContext()
                .getSystemService(android.app.UiModeManager.class).setApplicationNightMode(mode);
            return;
        }
        // No per-app night mode before Android 12: the whole device switches, as before.
        String value = mode == android.app.UiModeManager.MODE_NIGHT_YES ? "yes" : mode == android.app.UiModeManager.MODE_NIGHT_NO ? "no" : "auto";
        // Read to the end: the command has run once its output closes.
        try (var descriptor = InstrumentationRegistry.getInstrumentation().getUiAutomation().executeShellCommand("cmd uimode night " + value);
             var input = new java.io.FileInputStream(descriptor.getFileDescriptor())) {
            while (input.read() >= 0) { }
        }
    }
    private void control(EngineConnection connection, String origin, boolean enabled) throws Exception {
        try (var response = connection.getClient().newCall(new okhttp3.Request.Builder().url(origin + "/__fixture/connection-failure").header("X-Android-Fixture", "isolated")
            .post(okhttp3.RequestBody.create("{\"enabled\":" + enabled + ",\"status\":503}", okhttp3.MediaType.get("application/json"))).build()).execute()) { assertEquals(200, response.code()); }
    }
    @Test public void httpAppearance() throws Exception { run(InstrumentationRegistry.getArguments().getString("fixtureOrigin")); }
    @Test public void tlsAppearance() throws Exception { run(InstrumentationRegistry.getArguments().getString("tlsOrigin")); }
    private void run(String origin) throws Exception {
        assumeNotNull(origin);
        var context = InstrumentationRegistry.getInstrumentation().getTargetContext();
        var connection = EngineConnection.shared(context); connection.clearSession(true);
        try (var scenario = ActivityScenario.launch(MainActivity.class)) {
            web.awaitReady(scenario);
            web.evaluate(scenario, "localStorage.setItem('lang','en');localStorage.setItem('theme','system');localStorage.removeItem('soundsible:interface-size');localStorage.removeItem('soundsible:high-contrast');localStorage.removeItem('soundsible:custom-colors');localStorage.removeItem('soundsible:custom-scheme')");
            SharedUi ui = new SharedUi(scenario);
            ui.signIn(origin);
            String cookie = connection.cookieHeader(connection.getGeneration()); assertTrue(cookie != null);
            ui.go("/songs"); ui.rowMenu("member private song"); ui.choose("Available offline");
            var store = OfflineStore.shared(context); long generation = connection.getGeneration();
            long until = System.nanoTime() + TimeUnit.SECONDS.toNanos(40);
            while (store.local("member-track", generation) == null) { assertTrue("Private fixture copy becomes ready", System.nanoTime() < until); Thread.sleep(100); }
            observe(scenario);
            command(scenario, "action:'queue',index:0,tracks:[{source:'local',id:'member-track',title:'member private song',artist:'member artist'}]");
            waitFor(scenario, "window.__appearanceState.playing"); command(scenario, "action:'pause'"); command(scenario, "action:'seek',positionMs:20000");
            waitFor(scenario, "!window.__appearanceState.playWhenReady&&Math.abs(window.__appearanceState.positionMs-20000)<1000");
            String key = web.evaluate(scenario, "window.__appearanceState.items[0].key"), program = web.evaluate(scenario, "window.__appearanceState.programToken");
            open(scenario, "appearance");
            for (String palette : new String[]{"light", "dark", "system"}) theme(scenario, palette);
            night(android.app.UiModeManager.MODE_NIGHT_NO);
            waitFor(scenario, "!matchMedia('(prefers-color-scheme: dark)').matches");
            waitFor(scenario, "document.documentElement.dataset.theme==='light'"); bars(scenario, true);
            night(android.app.UiModeManager.MODE_NIGHT_YES);
            waitFor(scenario, "matchMedia('(prefers-color-scheme: dark)').matches&&document.documentElement.dataset.theme==='dark'"); bars(scenario, false);
            custom(scenario, "#172335", "system", "dark");
            night(android.app.UiModeManager.MODE_NIGHT_NO);
            waitFor(scenario, "!matchMedia('(prefers-color-scheme: dark)').matches&&document.documentElement.dataset.theme==='light'");
            bars(scenario, true);
            customMode(scenario, "dark", "dark");
            theme(scenario, "light");
            web.evaluate(scenario, "(()=>{const input=document.querySelector('[data-setting=language] select');input.value='es';input.dispatchEvent(new Event('change',{bubbles:true}))})()");
            waitFor(scenario, "document.documentElement.lang==='es'&&document.body.innerText.includes('Apariencia')");
            open(scenario, "accessibility");
            web.evaluate(scenario, "(()=>{const input=document.querySelector('#interface-size');input.value='2';input.dispatchEvent(new Event('input',{bubbles:true}));document.querySelector('[data-setting=high-contrast] input').click()})()");
            waitFor(scenario, "document.documentElement.dataset.interfaceSize==='large'&&document.documentElement.dataset.highContrast==='true'");
            assertEquals("true", web.evaluate(scenario, "document.documentElement.scrollWidth<=innerWidth+1&&Array.from(document.querySelectorAll('nav [data-nav-href]')).filter(b=>__ui.visible(b)).every(b=>b.getBoundingClientRect().height>=44&&b.getBoundingClientRect().right<=innerWidth+1)"));
            assertEquals(key, web.evaluate(scenario, "window.__appearanceState.items[0].key")); assertEquals(program, web.evaluate(scenario, "window.__appearanceState.programToken"));
            assertEquals("false", web.evaluate(scenario, "window.__appearanceState.playWhenReady"));
            assertTrue(cookie.equals(connection.cookieHeader(generation))); assertNotNull(store.local("member-track", generation));
            scenario.recreate(); ui.awaitPlayer(); observe(scenario);
            waitFor(scenario, "document.documentElement.lang==='es'&&document.documentElement.dataset.theme==='light'&&document.documentElement.dataset.interfaceSize==='large'&&document.documentElement.dataset.highContrast==='true'");
            bars(scenario, true); assertEquals(key, web.evaluate(scenario, "window.__appearanceState.items[0].key"));
            control(connection, origin, true); scenario.recreate(); ui.awaitPlayer(); observe(scenario);
            open(scenario, "appearance"); custom(scenario, "#fff1f4", "light", "light");
            assertEquals("\"large\"", web.evaluate(scenario, "document.documentElement.dataset.interfaceSize"));
            assertEquals(program, web.evaluate(scenario, "window.__appearanceState.programToken"));
            assertEquals(key, web.evaluate(scenario, "window.__appearanceState.items[0].key"));
            assertEquals("true", web.evaluate(scenario, "Math.abs(window.__appearanceState.positionMs-20000)<1000"));
            assertTrue(cookie.equals(connection.cookieHeader(generation))); assertNotNull(store.local("member-track", generation));
            assertEquals("false", web.evaluate(scenario, "Array.from(document.querySelectorAll('audio,video')).some(m=>!m.paused)"));
        } finally {
            // Back to following the system: the setting persists for the app across tests.
            night(android.app.UiModeManager.MODE_NIGHT_AUTO);
            if (!connection.getOrigin().isEmpty()) control(connection, origin, false);
            connection.clearSession(true);
        }
    }
}
