package com.soundsible.android;

import static org.junit.Assert.*;
import static org.junit.Assume.assumeNotNull;
import android.content.Context;
import androidx.test.core.app.ActivityScenario;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import org.json.JSONObject;
import org.json.JSONArray;
import org.junit.Test;
import org.junit.runner.RunWith;
import java.util.concurrent.TimeUnit;

/** Actual packaged menus, durable complete files and native playback with every engine API unavailable. */
@RunWith(AndroidJUnit4.class)
public class OfflineTest {
    private void waitFor(SharedUi ui, String condition) throws Exception {
        long deadline = System.nanoTime()+TimeUnit.SECONDS.toNanos(40);
        while(System.nanoTime()<deadline) { if(ui.check(condition)) return; Thread.sleep(100); }
        fail(condition+" body="+ui.eval("document.body.innerText")+" state="+ui.eval("JSON.stringify(window.__offline)")+" errors="+ui.eval("window.__offlineError")+" playback="+ui.eval("JSON.stringify(window.__play)"));
    }
    private void control(EngineConnection connection,String origin,String action,String body) throws Exception {
        try(okhttp3.Response response=connection.getClient().newCall(new okhttp3.Request.Builder().url(origin+"/__fixture/"+action).header("X-Android-Fixture","isolated").post(okhttp3.RequestBody.create(body,okhttp3.MediaType.get("application/json"))).build()).execute()) { assertEquals(200,response.code()); }
    }
    private int requests(EngineConnection connection,String origin) throws Exception {
        try(okhttp3.Response response=connection.getClient().newCall(new okhttp3.Request.Builder().url(origin+"/api/android-fixture/audio-stats").header("Cookie",connection.cookieHeader(connection.getGeneration())).build()).execute()) { assertEquals(200,response.code()); return new JSONObject(response.body().string()).getInt("total"); }
    }
    private void observe(SharedUi ui) throws Exception {
        ui.eval("window.addEventListener('error',e=>window.__offlineError=e.message);window.__offlineTimer && clearInterval(window.__offlineTimer);window.__offlineTimer=setInterval(()=>Capacitor.Plugins.SoundsibleOffline.command({action:'state',generation:"+EngineConnection.shared(InstrumentationRegistry.getInstrumentation().getTargetContext()).getGeneration()+"}).then(s=>window.__offline=s),200);window.__playTimer && clearInterval(window.__playTimer);window.__playTimer=setInterval(()=>Capacitor.Plugins.SoundsiblePlayback.state().then(s=>window.__play=s),200)");
    }
    private void prepare(SharedUi ui,long gen) throws Exception {
        ui.eval("window.__prepared=false;Capacitor.Plugins.SoundsibleOffline.command({action:'prepare',generation:"+gen+",tracks:[{id:'member-track',title:'member private song',artist:'member artist',album:'member album',podcast_episode_guid:null}],playlists:{}}).then(s=>{window.__offline=s;window.__prepared=true})");
        waitFor(ui,"window.__prepared===true");
    }
    @Test public void httpExplicitOffline() throws Exception { run(InstrumentationRegistry.getArguments().getString("fixtureOrigin")); }
    @Test public void verifiedTlsExplicitOffline() throws Exception { run(InstrumentationRegistry.getArguments().getString("tlsOrigin")); }
    private void run(String origin) throws Exception {
        assumeNotNull(origin);
        Context context=InstrumentationRegistry.getInstrumentation().getTargetContext();
        EngineConnection connection=EngineConnection.shared(context);connection.clearSession(true);
        OfflineStore store=connection.getOffline();
        try(ActivityScenario<MainActivity> scenario=ActivityScenario.launch(MainActivity.class)) {
            SharedUi ui=new SharedUi(scenario);
            ui.signIn(origin);
            ui.go("/songs");ui.reveal("member private song");observe(ui);
            // No standalone preparation button in the library shell.
            assertEquals("false",ui.eval("Array.from(document.querySelectorAll('button')).some(b=>__ui.visible(b)&&__ui.text(b)==='Available offline')"));
            ui.go("/playlists");ui.tap("Playlist options: member playlist");ui.choose("Available offline");
            waitFor(ui,"window.__offline?.items.length===1 && window.__offline.items[0].state==='ready'");
            long gen=connection.getGeneration();assertNotNull(store.local("member-track",gen));assertEquals(1,store.state(gen).getJSONArray("items").length());
            int before=requests(connection,origin);
            control(connection,origin,"connection-failure","{\"enabled\":true,\"status\":503}");
            scenario.recreate();ui.awaitPlayer();ui.go("/songs");ui.reveal("member private song");observe(ui);
            assertEquals("false",ui.eval("!!document.querySelector('#login-password')"));
            ui.playRow("member private song");
            waitFor(ui,"window.__play?.playing && window.__play.id==='member-track' && window.__play.items[0].offline===true");
            ui.tap("Pause");waitFor(ui,"window.__play?.playWhenReady===false");
            ui.seekTo(15);
            waitFor(ui,"window.__play?.positionMs>=14500 && !window.__play.playWhenReady");
            scenario.recreate();ui.awaitPlayer();observe(ui);waitFor(ui,"window.__play?.id==='member-track' && !window.__play.playWhenReady");
            ui.tap("Play");waitFor(ui,"window.__play?.playing");
            assertEquals("false",ui.eval("Array.from(document.querySelectorAll('audio')).some(a=>!a.paused)"));
            ui.dismissMiniPlayer();waitFor(ui,"window.__play?.items.length===0");
            control(connection,origin,"connection-failure","{\"enabled\":false}");assertEquals(before,requests(connection,origin));
            // Invalid batches do not alter existing copies; previews cannot be acquired implicitly.
            try { store.prepare(gen,new JSONArray("[{\"id\":\"A1111111111\",\"source\":\"preview\"}]"),new JSONObject());fail("preview accepted"); } catch(IllegalArgumentException expected) {}
            assertEquals(1,store.state(gen).getJSONArray("items").length());
            // Removal is local. Failure/partial download is never ready and remains explicitly recoverable.
            store.remove(gen,new JSONArray().put("member-track"));assertNull(store.local("member-track",gen));
            store.limit(gen,512L*1024*1024);
            control(connection,origin,"offline-body","{\"mode\":\"oversize\"}");prepare(ui,gen);
            waitFor(ui,"window.__offline?.items[0]?.error==='space'");assertNull(store.local("member-track",gen));
            control(connection,origin,"offline-body","{\"mode\":\"\"}");
            control(connection,origin,"stream-cut","{\"enabled\":true}");
            prepare(ui,gen);
            waitFor(ui,"window.__offline?.items[0]?.state==='error'");assertNull(store.local("member-track",gen));
            control(connection,origin,"stream-cut","{\"enabled\":false}");
            control(connection,origin,"offline-body","{\"mode\":\"invalid\"}");
            prepare(ui,gen);
            waitFor(ui,"window.__offline?.items[0]?.error==='integrity'");assertNull(store.local("member-track",gen));
            control(connection,origin,"offline-body","{\"mode\":\"\"}");
            control(connection,origin,"stream-delay","{\"enabled\":true}");
            prepare(ui,gen);
            waitFor(ui,"window.__offline?.items[0]?.state==='downloading'");store.remove(gen,new JSONArray().put("member-track"));Thread.sleep(5500);
            assertEquals(0,store.state(gen).getJSONArray("items").length());
            control(connection,origin,"stream-delay","{\"enabled\":false}");
            prepare(ui,gen);waitFor(ui,"window.__offline?.items[0]?.state==='ready'");assertNotNull(store.local("member-track",gen));
            // Explicit logout erases ready private copies even when no API is reachable.
            control(connection,origin,"connection-failure","{\"enabled\":true,\"status\":503}");ui.signOut();
            assertEquals(0,store.state(connection.getGeneration()).getJSONArray("items").length());
            assertFalse(new java.io.File(context.getFilesDir(),"offline").listFiles().length>0);
        } finally { control(connection,origin,"connection-failure","{\"enabled\":false}");control(connection,origin,"stream-cut","{\"enabled\":false}");control(connection,origin,"stream-delay","{\"enabled\":false}");control(connection,origin,"offline-body","{\"mode\":\"\"}");connection.clearSession(true); }
    }
}
