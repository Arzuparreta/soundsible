package com.soundsible.android;

import static org.junit.Assert.*;
import static org.junit.Assume.assumeNotNull;
import androidx.test.core.app.ActivityScenario;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import java.util.concurrent.TimeUnit;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;

/** Checks actual bridge requests and OS refusal, not the physical sensation. */
@RunWith(AndroidJUnit4.class)
public class FeedbackSettingsTest {
    private static final String HAPTICS="document.querySelector('[role=switch][aria-label=\"Vibration (haptics)\"]')";
    private void observe(SharedUi ui) throws Exception {
        ui.eval("window.__feedbackCalls=0;window.__feedbackAccepted=null;(()=>{const original=Capacitor.nativePromise.bind(Capacitor);Capacitor.nativePromise=(plugin,method,options)=>{if(plugin==='SoundsibleFeedback'&&method==='pulse')window.__feedbackCalls++;return original(plugin,method,options).then(value=>{if(plugin==='SoundsibleFeedback'&&method==='pulse')window.__feedbackAccepted=value.accepted;return value})}})()");
        ui.watchProgram("__feedbackState");
    }
    private void settings(SharedUi ui) throws Exception { ui.settings("accessibility"); ui.waitFor(HAPTICS); }
    /** The mini-player's play/pause, as a listener presses it. */
    private void transport(SharedUi ui,boolean playing) throws Exception {
        String button=ui.miniPlayer()+"?.querySelector('button[aria-label="+(playing?"Play":"Pause")+"]:not(:disabled)')";
        ui.waitFor(button); ui.eval(button+".click()");
        ui.waitFor("window.__feedbackState.playWhenReady==="+playing);
    }
    @Test public void httpFeedback() throws Exception {run(InstrumentationRegistry.getArguments().getString("fixtureOrigin"));}
    @Test public void tlsFeedback() throws Exception {run(InstrumentationRegistry.getArguments().getString("tlsOrigin"));}
    private void run(String origin) throws Exception {
        assumeNotNull(origin);
        var context=InstrumentationRegistry.getInstrumentation().getTargetContext();
        var info=context.getPackageManager().getPackageInfo(context.getPackageName(),android.content.pm.PackageManager.GET_PERMISSIONS);
        assertFalse(java.util.Arrays.asList(info.requestedPermissions).contains("android.permission.VIBRATE"));
        var connection=EngineConnection.shared(context); connection.clearSession(true);
        try(var scenario=ActivityScenario.launch(MainActivity.class)) {
            SharedUi ui=new SharedUi(scenario);
            ui.web.awaitReady(scenario);
            String original=ui.eval("localStorage.getItem('haptics')");
            try {
                ui.eval("localStorage.setItem('haptics','on')");
                ui.signIn(origin);
                ui.go("/songs");ui.reveal("member private song");
                observe(ui);
                ui.playRow("member private song");
                ui.waitFor("window.__feedbackState.playing",45);
                // A row starts playback without a pulse; the transport buttons pulse, as on the web.
                ui.eval("window.__feedbackCalls=0");
                transport(ui,false); ui.waitFor("window.__feedbackCalls===1&&typeof window.__feedbackAccepted==='boolean'");
                String program=ui.eval("window.__feedbackState.programToken"), keys=ui.eval("JSON.stringify(window.__feedbackState.items.map(i=>i.key))");
                String cookie=connection.cookieHeader(connection.getGeneration()); assertTrue(cookie!=null);
                settings(ui); ui.eval(HAPTICS+".click()");
                ui.waitFor("localStorage.getItem('haptics')==='off'&&"+HAPTICS+".getAttribute('aria-checked')==='false'");
                ui.eval("window.__feedbackCalls=0");
                transport(ui,true); transport(ui,false); assertEquals("0",ui.eval("window.__feedbackCalls"));
                scenario.recreate(); ui.awaitPlayer(); observe(ui);
                settings(ui); assertEquals("\"false\"",ui.eval(HAPTICS+".getAttribute('aria-checked')"));
                transport(ui,true); transport(ui,false); assertEquals("0",ui.eval("window.__feedbackCalls"));
                ui.eval(HAPTICS+".click()");
                ui.waitFor("localStorage.getItem('haptics')==='on'");ui.eval("window.__feedbackCalls=0");
                transport(ui,true); ui.waitFor("window.__feedbackCalls===1&&typeof window.__feedbackAccepted==='boolean'");
                assertEquals(program,ui.eval("window.__feedbackState.programToken")); assertEquals(keys,ui.eval("JSON.stringify(window.__feedbackState.items.map(i=>i.key))"));
                assertTrue(cookie.equals(connection.cookieHeader(connection.getGeneration())));
                scenario.onActivity(activity->activity.getBridge().getWebView().setHapticFeedbackEnabled(false));
                ui.eval("window.__feedbackRefused=null;Capacitor.Plugins.SoundsibleFeedback.pulse({kind:'hold'}).then(r=>window.__feedbackRefused=r.accepted)");
                ui.waitFor("window.__feedbackRefused===false");
                ui.eval("window.__feedbackInvalid=null;Capacitor.Plugins.SoundsibleFeedback.pulse({kind:'unknown'}).catch(e=>window.__feedbackInvalid=e.code)");
                ui.waitFor("window.__feedbackInvalid==='INVALID_FEEDBACK'");
                assertEquals("false",ui.eval("Array.from(document.querySelectorAll('audio')).some(a=>!a.paused)"));
            } finally {
                scenario.onActivity(activity->activity.getBridge().getWebView().setHapticFeedbackEnabled(true));
                ui.eval(original.equals("null")?"localStorage.removeItem('haptics')":"localStorage.setItem('haptics',"+original+")");
            }
        } finally {connection.clearSession(true);}
    }
}
