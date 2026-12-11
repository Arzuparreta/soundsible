package com.soundsible.android;

import static org.junit.Assert.*;
import static org.junit.Assume.assumeNotNull;
import android.content.Context;
import androidx.media3.common.MediaItem;
import androidx.media3.common.MediaMetadata;
import android.os.Bundle;
import androidx.test.core.app.ActivityScenario;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import java.util.concurrent.TimeUnit;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;

@androidx.media3.common.util.UnstableApi
@RunWith(AndroidJUnit4.class)
public class PodcastTest {
    private void command(SharedUi ui,String args) throws Exception {
        ui.eval("window.__podCommand=false;Capacitor.Plugins.SoundsiblePlayback.command({...window.__pod,"+args+"}).then(()=>window.__podCommand=true).catch(e=>window.__podError=e.message)");
        ui.waitFor("window.__podCommand===true");
    }
    private void openShow(SharedUi ui) throws Exception {
        ui.go("/podcasts");ui.tapPrefixed("member fixture podcast");
        ui.waitFor("__ui.row('member fixture episode')",40);
    }
    private JSONObject api(EngineConnection connection,String origin,String path,String body) throws Exception {
        okhttp3.Request.Builder request=new okhttp3.Request.Builder().url(origin+path);
        String cookie=connection.cookieHeader(connection.getGeneration());if(cookie!=null)request.header("Cookie",cookie);
        if(body!=null)request.post(okhttp3.RequestBody.create(body,okhttp3.MediaType.get("application/json")));
        if(path.startsWith("/__fixture/"))request.header("X-Android-Fixture","isolated");
        try(okhttp3.Response response=connection.getClient().newCall(request.build()).execute()){assertEquals(200,response.code());return new JSONObject(response.body().string());}
    }
    @Test public void httpPodcastResumeAndSeek() throws Exception {run(InstrumentationRegistry.getArguments().getString("fixtureOrigin"));}
    @Test public void tlsPodcastResumeAndSeek() throws Exception {run(InstrumentationRegistry.getArguments().getString("tlsOrigin"));}
    private void run(String origin) throws Exception {
        assumeNotNull(origin);Context context=InstrumentationRegistry.getInstrumentation().getTargetContext();EngineConnection connection=EngineConnection.shared(context);connection.clearSession(true);
        try(ActivityScenario<MainActivity> scenario=ActivityScenario.launch(MainActivity.class)) {
            SharedUi ui=new SharedUi(scenario);
            ui.signIn(origin);ui.watchProgram("__pod");
            JSONObject initial=api(connection,origin,"/api/android-fixture/podcast-stats",null);
            openShow(ui);ui.playRow("member fixture episode");
            ui.waitFor("window.__pod?.playing && window.__pod.items[0]?.source==='podcast' && window.__pod.seekable",40);
            assertEquals("false",ui.eval("Array.from(document.querySelectorAll('audio')).some(a=>!a.paused)"));
            command(ui,"action:'pause'");command(ui,"action:'seek',positionMs:120000");
            ui.waitFor("!window.__pod.playWhenReady && Math.abs(window.__pod.positionMs-120000)<1000");
            ui.openPlayer();ui.tapInPlayer("Skip forward 15 seconds");
            ui.waitFor("Math.abs(window.__pod.positionMs-135000)<1000 && !window.__pod.playWhenReady");
            ui.tapInPlayer("Skip back 15 seconds");ui.waitFor("Math.abs(window.__pod.positionMs-120000)<1000");
            ui.closePlayer();
            scenario.recreate();ui.awaitPlayer();ui.watchProgram("__pod");
            ui.waitFor("window.__pod?.items[0]?.source==='podcast' && !window.__pod.playWhenReady && Math.abs(window.__pod.positionMs-120000)<1000",40);
            command(ui,"action:'stop'");ui.waitFor("window.__pod.items.length===0");
            openShow(ui);ui.playRow("member fixture episode");
            ui.waitFor("window.__pod?.playing && window.__pod.positionMs>=119000 && window.__pod.positionMs<125000",40);
            command(ui,"action:'pause'");
            api(connection,origin,"/__fixture/podcast","{\"media_status\":503}");
            command(ui,"action:'seek',positionMs:590000");
            ui.waitFor("window.__pod.errorStatus===503 && window.__pod.errorKind==='server'",40);
            api(connection,origin,"/__fixture/podcast","{\"media_status\":0}");
            ui.waitFor(ui.miniPlayer()+"?.querySelector('button[aria-label=Retry]')");ui.eval(ui.miniPlayer()+".querySelector('button[aria-label=Retry]').click()");
            ui.waitFor("!window.__pod.error && window.__pod.state===3 && !window.__pod.playWhenReady && window.__pod.positionMs>=589000",40);
            ui.openPlayer();ui.tapInPlayer("Skip forward 15 seconds");ui.waitFor("window.__pod.positionMs>=599000 && !window.__pod.playWhenReady");
            ui.closePlayer();
            assertEquals("false",ui.eval("JSON.stringify(window.__pod.items).includes('stream_token') || JSON.stringify(window.__pod.items).includes('podcasts/stream')"));
            command(ui,"action:'seek',positionMs:120000");
            api(connection,origin,"/__fixture/podcast","{\"acquire_episode\":true}");
            // Settings → Library → Reload picks up the copy the station made.
            ui.settings("library");ui.tap("Reload");
            openShow(ui);ui.tap("Downloaded only");ui.waitFor("__ui.row('member fixture episode')",40);
            ui.playRow("member fixture episode");
            ui.waitFor("window.__pod?.id==='member-podcast-acquired' && window.__pod.playing && window.__pod.positionMs>=119000 && window.__pod.positionMs<125000 && window.__pod.items[0]?.mediaKind==='podcast_episode'",40);
            JSONObject stats=api(connection,origin,"/api/android-fixture/podcast-stats",null);
            assertEquals(initial.getJSONArray("peek_requests").length(),stats.getJSONArray("peek_requests").length());
            assertTrue(stats.getJSONArray("media_requests").length()>initial.getJSONArray("media_requests").length());
            var records=stats.getJSONArray("upstream");for(int i=0;i<records.length();i++)assertFalse(records.getJSONObject(i).getBoolean("cookie_present"));
        } finally { if(!connection.getOrigin().isEmpty() && connection.cookieHeader(connection.getGeneration())!=null)api(connection,origin,"/__fixture/podcast","{\"media_status\":0}");connection.clearSession(true); }
    }
    @Test public void progressJoinsAcquiredCopiesAndIsolatesAccounts() {
        Context context=InstrumentationRegistry.getInstrumentation().getTargetContext();PodcastProgressStore store=new PodcastProgressStore(context);
        String enclosure="https://podcasts.fixture.example/progress/"+java.util.UUID.randomUUID();
        Bundle a=new Bundle();a.putBoolean(ProgramQueue.PODCAST,true);a.putString(ProgramQueue.ENCLOSURE,enclosure);a.putString(ProgramQueue.PROFILE,"server|member");a.putString(ProgramQueue.EPISODE,"guid");a.putString(ProgramQueue.FEED,"feed");
        MediaItem streamed=new MediaItem.Builder().setMediaId("streamed-guid").setMediaMetadata(new MediaMetadata.Builder().setExtras(a).build()).build();
        MediaItem acquired=streamed.buildUpon().setMediaId("acquired-id").build();store.save(streamed,45000,60000,false);assertEquals(45000,store.position(acquired));
        Bundle local=new Bundle(a);local.remove(ProgramQueue.ENCLOSURE);MediaItem noUrl=acquired.buildUpon().setMediaMetadata(new MediaMetadata.Builder().setExtras(local).build()).build();assertEquals(45000,store.position(noUrl));
        store.save(noUrl,30000,60000,false);assertEquals(30000,store.position(streamed));
        Bundle b=new Bundle(a);b.putString(ProgramQueue.PROFILE,"server|owner");MediaItem other=streamed.buildUpon().setMediaMetadata(new MediaMetadata.Builder().setExtras(b).build()).build();assertEquals(0,store.position(other));
        store.save(acquired,60000,60000,true);assertEquals(0,store.position(streamed));
        store.save(acquired,60000,-1,false);assertEquals(0,store.position(streamed));
        store.save(acquired,15000,-1,false);assertEquals(15000,store.position(streamed));
    }
}
