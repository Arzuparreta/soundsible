package com.soundsible.android;

import static org.junit.Assert.*;
import static org.junit.Assume.assumeNotNull;
import androidx.test.core.app.ActivityScenario;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import org.json.JSONObject;
import org.json.JSONArray;
import org.junit.Test;
import org.junit.runner.RunWith;
import java.util.concurrent.TimeUnit;

/** Real queue/pipeline/hash/library; synthetic provider bytes, native preview remains its occurrence. */
@RunWith(AndroidJUnit4.class)
public class AcquisitionTest {
    private JSONObject api(EngineConnection connection,String origin,String path,String body,String method) throws Exception {
        var builder=new okhttp3.Request.Builder().url(origin+path).header("X-Android-Fixture","isolated");
        String cookie=connection.cookieHeader(connection.getGeneration());if(cookie!=null)builder.header("Cookie",cookie);
        if(!method.equals("GET"))builder.method(method,body==null?null:okhttp3.RequestBody.create(body,okhttp3.MediaType.get("application/json")));
        try(var response=connection.getClient().newCall(builder.build()).execute()){assertEquals(path+": "+response.code(),200,response.code());return new JSONObject(response.body().string());}
    }
    @Test public void httpAcquisition() throws Exception {run(InstrumentationRegistry.getArguments().getString("fixtureOrigin"));}
    @Test public void tlsAcquisition() throws Exception {run(InstrumentationRegistry.getArguments().getString("tlsOrigin"));}
    private void run(String origin) throws Exception {
        assumeNotNull(origin);var connection=EngineConnection.shared(InstrumentationRegistry.getInstrumentation().getTargetContext());connection.clearSession(true);JSONArray savedBefore=null;
        try(var scenario=ActivityScenario.launch(MainActivity.class)){
            SharedUi ui=new SharedUi(scenario);
            ui.signIn(origin);
            savedBefore=api(connection,origin,"/api/library/saved",null,"GET").getJSONArray("saved");
            ui.go("/songs");ui.watchProgram("__acquisition");ui.playRow("member saved song");
            ui.waitFor("window.__acquisition?.id==='B1111111111' && window.__acquisition.playing && window.__acquisition.ready",50);
            ui.tap("Pause");ui.waitFor("!window.__acquisition.playWhenReady");
            ui.command("action:'seek',positionMs:20000");ui.waitFor("Math.abs(window.__acquisition.positionMs-20000)<1000");
            String keys=ui.eval("JSON.stringify(window.__acquisition.items.map(i=>i.key))"),token=ui.eval("window.__acquisition.queueToken");
            api(connection,origin,"/__fixture/acquisition","{\"failNext\":1,\"hold\":true}","POST");
            ui.rowMenu("member saved song");ui.choose("Download");
            ui.go("/downloads");ui.waitFor("document.querySelector('[data-app-outlet] button[aria-label=Retry]')",50);
            ui.eval("document.querySelector('[data-app-outlet] button[aria-label=Retry]').click()");
            ui.waitFor("document.querySelector('[data-app-outlet] button[aria-label=Cancel]')",50);
            // Held until seen running, then let go: no race with how fast the panel renders.
            api(connection,origin,"/__fixture/acquisition","{\"hold\":false}","POST");
            ui.waitFor("!document.querySelector('[data-app-outlet] button[aria-label=Cancel]') && !document.querySelector('[data-app-outlet] button[aria-label=Retry]')",50);
            String acquiredId=null,acquiredTitle=null;var tracks=api(connection,origin,"/api/library",null,"GET").getJSONArray("tracks");for(int i=0;i<tracks.length();i++){var row=tracks.getJSONObject(i);if(row.optString("youtube_id").equals("B1111111111")){acquiredId=row.getString("id");acquiredTitle=row.getString("title");}}
            assertNotNull("Completed job must have a real acquired library source",acquiredId);assertNotEquals("B1111111111",acquiredId);
            ui.go("/songs");ui.reveal(acquiredTitle);
            // The acquired copy is the row the native programme is playing: the preview occurrence kept its place.
            ui.waitFor("__ui.rowOf("+SharedUi.quote(acquiredTitle)+")?.hasAttribute('data-now-playing')");
            assertEquals(keys,ui.eval("JSON.stringify(window.__acquisition.items.map(i=>i.key))"));assertEquals(token,ui.eval("window.__acquisition.queueToken"));assertEquals("true",ui.eval("window.__acquisition.id==='B1111111111' && window.__acquisition.items[0].source==='preview' && !window.__acquisition.playWhenReady && Math.abs(window.__acquisition.positionMs-20000)<1000"));
            api(connection,origin,"/__fixture/acquisition","{\"hold\":true}","POST");
            ui.search("fixture");ui.reveal("fixture resolved song");
            ui.rowMenu("fixture resolved song");ui.choose("Download");
            long queuedUntil=System.nanoTime()+TimeUnit.SECONDS.toNanos(15);boolean queued=false;
            while(!queued){var jobs=api(connection,origin,"/api/downloader/queue/status",null,"GET").getJSONArray("queue");for(int i=0;i<jobs.length();i++)queued |= jobs.getJSONObject(i).optString("video_id").equals("C1111111111");if(!queued){assertTrue("Wait for accepted intake before leaving Search",System.nanoTime()<queuedUntil);Thread.sleep(100);}}
            ui.go("/downloads");ui.waitFor("document.querySelector('[data-app-outlet] button[aria-label=Cancel]')",50);
            long activeUntil=System.nanoTime()+TimeUnit.SECONDS.toNanos(10);while(api(connection,origin,"/__fixture/acquisition",null,"GET").getInt("active")==0){assertTrue(System.nanoTime()<activeUntil);Thread.sleep(100);}
            ui.eval("document.querySelector('[data-app-outlet] button[aria-label=Cancel]').click()");ui.waitFor("!document.querySelector('[data-app-outlet] button[aria-label=Cancel]')");
            api(connection,origin,"/__fixture/acquisition","{\"hold\":false}","POST");
            long until=System.nanoTime()+TimeUnit.SECONDS.toNanos(15);while(api(connection,origin,"/__fixture/acquisition",null,"GET").getInt("active")>0){assertTrue(System.nanoTime()<until);Thread.sleep(100);}Thread.sleep(1000);
            tracks=api(connection,origin,"/api/library",null,"GET").getJSONArray("tracks");for(int i=0;i<tracks.length();i++)assertNotEquals("Cancelled job cannot promote a song", "C1111111111",tracks.getJSONObject(i).optString("youtube_id"));
            assertEquals(keys,ui.eval("JSON.stringify(window.__acquisition.items.map(i=>i.key))"));assertEquals(token,ui.eval("window.__acquisition.queueToken"));assertEquals("false",ui.eval("Array.from(document.querySelectorAll('audio')).some(a=>!a.paused)"));
            ui.go("/songs");ui.playRow(acquiredTitle);
            ui.waitFor("window.__acquisition.id==="+JSONObject.quote(acquiredId)+" && window.__acquisition.ready && window.__acquisition.playing && window.__acquisition.items[window.__acquisition.index].source==='local'",50);
            assertEquals("false",ui.eval("Array.from(document.querySelectorAll('audio')).some(a=>!a.paused)"));
            ui.command("action:'stop'");ui.waitFor("!window.__acquisition.items.length");
        }finally{
            try{
                if(connection.cookieHeader(connection.getGeneration())!=null){
                    var jobs=api(connection,origin,"/api/downloader/queue/status",null,"GET").getJSONArray("queue");for(int i=0;i<jobs.length();i++){var row=jobs.getJSONObject(i);if(java.util.Set.of("B1111111111","C1111111111").contains(row.optString("video_id")))api(connection,origin,"/api/downloader/queue/"+row.getString("id"),null,"DELETE");}
                    var tracks=api(connection,origin,"/api/library",null,"GET").getJSONArray("tracks");for(int i=0;i<tracks.length();i++){var row=tracks.getJSONObject(i);if(java.util.Set.of("B1111111111","C1111111111").contains(row.optString("youtube_id")))api(connection,origin,"/api/library/tracks/"+row.getString("id"),null,"DELETE");}
                    api(connection,origin,"/__fixture/acquisition","{\"delaySeconds\":2,\"failNext\":0}","POST");
                    if(savedBefore!=null)api(connection,origin,"/api/library/saved/set",new JSONObject().put("entries",savedBefore).put("saved",true).toString(),"POST");
                }
            }finally{connection.clearSession(true);}
        }
    }
}
