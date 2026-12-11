package com.soundsible.android;

import static org.junit.Assert.*;
import static org.junit.Assume.assumeNotNull;
import android.content.Context;
import androidx.test.core.app.ActivityScenario;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import java.util.concurrent.TimeUnit;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;

/** Real directory -> feed -> follow -> durable acquire/retry -> local native episode. */
@RunWith(AndroidJUnit4.class)
public class PodcastDirectoryTest {
    private JSONObject api(EngineConnection connection,String origin,String path,String body) throws Exception {
        okhttp3.Request.Builder request=new okhttp3.Request.Builder().url(origin+path);
        String cookie=connection.cookieHeader(connection.getGeneration());if(cookie!=null)request.header("Cookie",cookie);
        if(body!=null)request.post(okhttp3.RequestBody.create(body,okhttp3.MediaType.get("application/json")));
        if(path.startsWith("/__fixture/"))request.header("X-Android-Fixture","isolated");
        try(okhttp3.Response response=connection.getClient().newCall(request.build()).execute()){assertEquals(response.body()==null?"":response.peekBody(1000).string(),200,response.code());return new JSONObject(response.body().string());}
    }
    private boolean subscribed(EngineConnection connection,String origin) throws Exception {
        var subscriptions=api(connection,origin,"/api/library",null).getJSONArray("podcast_subscriptions");
        for(int i=0;i<subscriptions.length();i++)if(subscriptions.getJSONObject(i).optString("rss_url").endsWith("/directory/feed.xml"))return true;
        return false;
    }
    private void awaitSubscribed(EngineConnection connection,String origin,boolean expected) throws Exception {
        long until=System.nanoTime()+TimeUnit.SECONDS.toNanos(20);
        while(subscribed(connection,origin)!=expected){assertTrue(System.nanoTime()<until);Thread.sleep(100);}
    }
    private JSONObject acquired(EngineConnection connection,String origin) throws Exception {
        var tracks=api(connection,origin,"/api/library",null).getJSONArray("tracks");
        for(int i=0;i<tracks.length();i++)if(tracks.getJSONObject(i).optString("podcast_episode_guid").equals("directory-episode-guid"))return tracks.getJSONObject(i);
        return null;
    }
    private boolean episodeFailed(EngineConnection connection,String origin) throws Exception {
        var queue=api(connection,origin,"/api/downloader/queue/status",null).getJSONArray("queue");
        for(int i=0;i<queue.length();i++) {
            JSONObject item=queue.getJSONObject(i);
            if(item.optString("episode_guid").equals("directory-episode-guid") && item.optString("status").equals("failed"))return true;
        }
        return false;
    }
    @Test public void httpDirectoryFollowAndAcquire() throws Exception {run(InstrumentationRegistry.getArguments().getString("fixtureOrigin"));}
    @Test public void tlsDirectoryFollowAndAcquire() throws Exception {run(InstrumentationRegistry.getArguments().getString("tlsOrigin"));}
    private void run(String origin) throws Exception {
        assumeNotNull(origin);Context context=InstrumentationRegistry.getInstrumentation().getTargetContext();EngineConnection connection=EngineConnection.shared(context);connection.clearSession(true);
        try(ActivityScenario<MainActivity> scenario=ActivityScenario.launch(MainActivity.class)) {
            SharedUi ui=new SharedUi(scenario);
            ui.signIn(origin);
            ui.watchProgram("__directory");
            String search="input[type=search][aria-label=\"Search podcasts…\"]";
            ui.go("/podcasts");ui.tap("Search podcasts…");ui.waitFor("document.querySelector('"+search+"')");
            ui.eval("__ui.type('"+search+"','fixture')");
            ui.waitFor("__ui.row('fixture directory podcast')",60);ui.eval("__ui.row('fixture directory podcast').click()");
            ui.waitFor("__ui.row('fixture directory episode')",60);
            assertFalse(subscribed(connection,origin));
            ui.playRow("fixture directory episode");ui.waitFor("window.__directory?.playing && window.__directory.id==='directory-episode-guid'",60);
            ui.eval("Capacitor.Plugins.SoundsiblePlayback.command({...window.__directory,action:'pause'}).then(()=>Capacitor.Plugins.SoundsiblePlayback.command({...window.__directory,action:'seek',positionMs:60000}))");ui.waitFor("!window.__directory.playWhenReady && Math.abs(window.__directory.positionMs-60000)<1000");
            ui.tap("Subscribe");
            awaitSubscribed(connection,origin,true);
            ui.waitFor("__ui.control('Subscribed')||!__ui.control('Subscribe')");
            api(connection,origin,"/__fixture/podcast","{\"enclosure_status\":503}");
            // Subscribing reloads the episode list, which can replace the row being pressed.
            long until=System.nanoTime()+TimeUnit.SECONDS.toNanos(30);
            while(true){ui.rowMenu("fixture directory episode");ui.waitFor("__ui.menus().length");if(ui.check("__ui.item('Download episode')&&!__ui.item('Download episode').disabled"))break;ui.dismiss();assertTrue(System.nanoTime()<until);Thread.sleep(500);}
            ui.choose("Download episode");
            // A failed download leaves the episode downloadable again, as on the web.
            until=System.nanoTime()+TimeUnit.SECONDS.toNanos(60);
            while(!episodeFailed(connection,origin)){assertTrue("Episode download never failed",System.nanoTime()<until);Thread.sleep(200);}
            api(connection,origin,"/__fixture/podcast","{\"enclosure_status\":0}");
            // The page learns of the failure from the downloads queue, moments after the engine.
            until=System.nanoTime()+TimeUnit.SECONDS.toNanos(30);
            while(true){ui.rowMenu("fixture directory episode");ui.waitFor("__ui.menus().length");if(ui.check("__ui.item('Download episode')&&!__ui.item('Download episode').disabled"))break;ui.dismiss();assertTrue(System.nanoTime()<until);Thread.sleep(500);}
            ui.choose("Download episode");
            until=System.nanoTime()+TimeUnit.SECONDS.toNanos(60);
            while(acquired(connection,origin)==null){assertTrue(System.nanoTime()<until);Thread.sleep(200);}
            JSONObject episode=acquired(connection,origin);String id=episode.getString("id");assertEquals("podcast_episode",episode.getString("media_kind"));
            // "Downloaded only" lists the episode once the page knows its file.
            ui.tap("Downloaded only");ui.waitFor("__ui.row('fixture directory episode')",60);ui.tap("Downloaded only");
            ui.playRow("fixture directory episode");
            ui.waitFor("window.__directory?.id==="+JSONObject.quote(id)+" && window.__directory.playing && window.__directory.items[0]?.source==='local' && window.__directory.positionMs>=59000 && window.__directory.positionMs<65000",60);
            ui.tap("More options");ui.choose("Unfollow");
            awaitSubscribed(connection,origin,false);
            assertFalse(subscribed(connection,origin));
            assertTrue(api(connection,origin,"/api/library",null).getJSONArray("tracks").toString().contains(id));
            assertEquals("false",ui.eval("Array.from(document.querySelectorAll('audio')).some(a=>!a.paused)"));
        } finally {if(!connection.getOrigin().isEmpty() && connection.cookieHeader(connection.getGeneration())!=null)api(connection,origin,"/__fixture/podcast","{\"enclosure_status\":0}");connection.clearSession(true);}
    }
}
