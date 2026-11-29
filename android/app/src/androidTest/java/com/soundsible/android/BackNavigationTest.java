package com.soundsible.android;

import static org.junit.Assert.*;
import static org.junit.Assume.assumeNotNull;
import android.content.Intent;
import android.os.SystemClock;
import android.view.InputDevice;
import android.view.KeyCharacterMap;
import android.view.KeyEvent;
import androidx.test.core.app.ActivityScenario;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;
import java.util.concurrent.TimeUnit;

/** Real system Back through native routes/modals/root, retaining one paused program and account. */
@RunWith(AndroidJUnit4.class)
public class BackNavigationTest {
    private final android.app.Instrumentation instrumentation=InstrumentationRegistry.getInstrumentation();
    private void back() {
        long now=SystemClock.uptimeMillis();
        assertTrue(instrumentation.getUiAutomation().injectInputEvent(new KeyEvent(now,now,KeyEvent.ACTION_DOWN,KeyEvent.KEYCODE_BACK,0,0,KeyCharacterMap.VIRTUAL_KEYBOARD,0,KeyEvent.FLAG_FROM_SYSTEM,InputDevice.SOURCE_KEYBOARD),true));
        SystemClock.sleep(80);
        assertTrue(instrumentation.getUiAutomation().injectInputEvent(new KeyEvent(now,SystemClock.uptimeMillis(),KeyEvent.ACTION_UP,KeyEvent.KEYCODE_BACK,0,0,KeyCharacterMap.VIRTUAL_KEYBOARD,0,KeyEvent.FLAG_FROM_SYSTEM,InputDevice.SOURCE_KEYBOARD),true));
        SystemClock.sleep(500);
    }
    private void awaitBackground() throws Exception {
        long until=System.nanoTime()+TimeUnit.SECONDS.toNanos(15);String own=instrumentation.getTargetContext().getPackageName();
        while(System.nanoTime()<until){var root=instrumentation.getUiAutomation().getRootInActiveWindow();if(root!=null&&!own.equals(String.valueOf(root.getPackageName())))return;Thread.sleep(100);}
        fail("Root Back must minimize the app");
    }
    private void foreground(){var context=instrumentation.getTargetContext();context.startActivity(new Intent(context,MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK|Intent.FLAG_ACTIVITY_REORDER_TO_FRONT));}
    private void fixture(EngineConnection connection,String origin,String action) throws Exception {
        var request=new okhttp3.Request.Builder().url(origin+"/__fixture/"+action).header("X-Android-Fixture","isolated").post(okhttp3.RequestBody.create("{\"account\":\"member\"}",okhttp3.MediaType.get("application/json"))).build();
        try(var response=connection.getClient().newCall(request).execute()){assertEquals(200,response.code());}
    }
    @Test public void httpBack() throws Exception {run(InstrumentationRegistry.getArguments().getString("fixtureOrigin"));}
    @Test public void tlsBack() throws Exception {run(InstrumentationRegistry.getArguments().getString("tlsOrigin"));}
    private void run(String origin) throws Exception {
        assumeNotNull(origin);var connection=EngineConnection.shared(instrumentation.getTargetContext());connection.clearSession(true);
        try(var scenario=ActivityScenario.launch(MainActivity.class)){
            SharedUi ui=new SharedUi(scenario);
            ui.signIn(origin);
            ui.go("/songs");ui.watchProgram("__backState");ui.playRow("member private song");
            ui.waitFor("window.__backState?.ready && window.__backState.playing",45);ui.tap("Pause");ui.waitFor("!window.__backState.playWhenReady");
            ui.command("action:'seek',positionMs:20000");ui.waitFor("Math.abs(window.__backState.positionMs-20000)<1000");
            String keys=ui.eval("JSON.stringify(window.__backState.items.map(i=>i.key))"),token=ui.eval("window.__backState.queueToken"),cookie=connection.cookieHeader(connection.getGeneration());
            ui.go("/playlists");ui.tapPrefixed("member playlist");ui.waitFor("location.hash.startsWith('#/playlists/')");
            back();ui.waitFor("location.hash==='#/playlists'");
            back();ui.waitFor("location.hash==='#/songs'");
            ui.rowMenu("member private song");ui.waitFor("__ui.menus().length");back();ui.waitFor("!__ui.menus().length");
            ui.rowMenu("member private song");ui.choose("Edit details");ui.waitFor("__ui.control('Save')");back();ui.waitFor("!__ui.menus().length&&!__ui.control('Save')");
            ui.openPlayer();back();ui.waitFor("!"+ui.player()+"&&location.hash==='#/songs'");
            ui.go("/podcasts");ui.tap("Search podcasts…");ui.waitFor("document.querySelector('input[type=search][aria-label=\"Search podcasts…\"]')");
            ui.eval("__ui.type('input[type=search][aria-label=\"Search podcasts…\"]','fixture');document.activeElement?.blur()");
            ui.waitFor("__ui.row('fixture directory podcast')",45);ui.eval("__ui.row('fixture directory podcast').click()");
            ui.waitFor("location.hash.startsWith('#/podcasts/')");
            back();ui.waitFor("location.hash.startsWith('#/podcasts')&&!location.hash.startsWith('#/podcasts/')");
            back();ui.waitFor("location.hash==='#/songs'");
            ui.go("/downloads");back();ui.waitFor("location.hash==='#/songs'");
            back();ui.waitFor("location.hash==='#/'||location.hash===''");
            back();awaitBackground();foreground();ui.awaitPlayer();ui.waitFor("window.__backState?.ready");
            assertEquals(keys,ui.eval("JSON.stringify(window.__backState.items.map(i=>i.key))"));assertEquals(token,ui.eval("window.__backState.queueToken"));assertEquals("true",ui.eval("!window.__backState.playWhenReady && Math.abs(window.__backState.positionMs-20000)<1000"));assertTrue("Back preserves the private session",java.util.Objects.equals(cookie,connection.cookieHeader(connection.getGeneration())));assertEquals("false",ui.eval("Array.from(document.querySelectorAll('audio')).some(a=>!a.paused)"));
            ui.go("/songs");ui.rowMenu("member private song");ui.waitFor("__ui.menus().length");fixture(connection,origin,"revoke");fixture(connection,origin,"event");
            ui.waitFor("document.querySelector('#login-password') && !__ui.menus().length && !document.body.innerText.includes('member private song')",45);ui.waitFor("window.__backState?.items.length===0");
        }finally{connection.clearSession(true);}
    }
}
