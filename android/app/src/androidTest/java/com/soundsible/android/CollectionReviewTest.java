package com.soundsible.android;

import static org.junit.Assert.*;
import static org.junit.Assume.assumeNotNull;
import androidx.test.core.app.ActivityScenario;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import java.util.concurrent.TimeUnit;
import org.json.JSONObject;
import org.json.JSONArray;
import org.junit.Test;
import org.junit.runner.RunWith;

/** Real Core review/skip/cancel/retry, including acquisition without a prior resolution. */
@RunWith(AndroidJUnit4.class)
public class CollectionReviewTest {
    private JSONObject api(EngineConnection connection,String origin,String path,JSONObject body,String method) throws Exception {
        var request=new okhttp3.Request.Builder().url(origin+path);
        String cookie=connection.cookieHeader(connection.getGeneration()); if(cookie!=null) request.header("Cookie",cookie);
        if(path.startsWith("/__fixture/")) request.header("X-Android-Fixture","isolated");
        if(!method.equals("GET")) request.method(method,body==null?null:okhttp3.RequestBody.create(body.toString(),okhttp3.MediaType.get("application/json")));
        try(var response=connection.getClient().newCall(request.build()).execute()) { assertEquals(path,200,response.code()); return new JSONObject(response.body().string()); }
    }
    private JSONObject job(EngineConnection connection,String origin,String album) throws Exception {
        return api(connection,origin,"/api/catalog/album/download?deezer_id="+album,null,"GET").getJSONObject("job");
    }
    private void awaitState(EngineConnection connection,String origin,String album,String expected) throws Exception {
        long until=System.nanoTime()+TimeUnit.SECONDS.toNanos(45);
        while(!job(connection,origin,album).getString("state").equals(expected)) { assertTrue("Collection did not reach "+expected,System.nanoTime()<until); Thread.sleep(200); }
    }
    @Test public void httpReviewChoice() throws Exception {run(false,"choose");}
    @Test public void tlsReviewChoice() throws Exception {run(true,"choose");}
    @Test public void httpExplicitSkip() throws Exception {run(false,"skip");}
    @Test public void tlsExplicitSkip() throws Exception {run(true,"skip");}
    @Test public void httpRetryAcquisition() throws Exception {run(false,"retry");}
    @Test public void tlsRetryAcquisition() throws Exception {run(true,"retry");}
    @Test public void httpCancelResolution() throws Exception {run(false,"cancel");}
    @Test public void tlsCancelResolution() throws Exception {run(true,"cancel");}
    private void run(boolean tls,String action) throws Exception {
        String origin=InstrumentationRegistry.getArguments().getString(tls?"tlsOrigin":"fixtureOrigin"); assumeNotNull(origin);
        String album=java.util.Map.of("choose","920002","skip","920003","retry","920004","cancel","920005").get(action);
        String video=java.util.Map.of("choose","D1111111111","skip","B1111111111","retry","E1111111111","cancel","A1111111111").get(action);
        var connection=EngineConnection.shared(InstrumentationRegistry.getInstrumentation().getTargetContext()); connection.clearSession(true);
        JSONArray savedBefore=null;
        try(var scenario=ActivityScenario.launch(MainActivity.class)) {
            SharedUi ui=new SharedUi(scenario);
            ui.signIn(origin);
            savedBefore=api(connection,origin,"/api/library/saved",null,"GET").getJSONArray("saved");
            ui.go("/songs"); ui.watchProgram("__review"); ui.playRow("member private song");
            ui.waitFor("window.__review?.playing && window.__review.ready",45);
            String originalId=ui.eval("window.__review.id"), originalKeys=ui.eval("JSON.stringify(window.__review.items.map(i=>i.key))");
            String albumTitle="fixture review album "+action;
            ui.search("fixture review "+action); ui.tap(albumTitle);
            ui.waitFor("__ui.row("+SharedUi.quote("fixture review song "+action)+")");
            ui.entityOptions(albumTitle); ui.choose("Download the album");
            // The initial loading label appears while the start request is in flight.
            ui.waitFor("Array.from(document.querySelectorAll('[data-app-outlet] button')).some(b=>/^Options: (Downloading [0-9]+ of [0-9]+|Review [0-9]+)$/.test(b.getAttribute('aria-label')??''))",45);
            if(action.equals("cancel")) {
                String durableId=job(connection,origin,album).getString("id");
                ui.entityOptions(albumTitle); ui.choosePrefixed("Downloading"); ui.tap("Stop the download");
                long cancelledUntil=System.nanoTime()+TimeUnit.SECONDS.toNanos(15);
                while(!api(connection,origin,"/api/migration/jobs/"+durableId,null,"GET").getJSONObject("job").getString("state").equals("cancelled")) { assertTrue(System.nanoTime()<cancelledUntil); Thread.sleep(100); }
                // The collection status endpoint hides the cancelled job.
                ui.waitFor("!__ui.control('Stop the download')");
            } else {
                awaitState(connection,origin,album,"needs_review");
                ui.waitFor("Array.from(document.querySelectorAll('[data-app-outlet] button')).some(b=>b.getAttribute('aria-label')==='Options: Review 1')",45);
                ui.entityOptions(albumTitle); ui.choosePrefixed("Review"); ui.waitFor("__ui.item('Skip')");
                if(action.equals("skip")) { ui.choose("Skip"); awaitState(connection,origin,album,"completed"); assertEquals(1,job(connection,origin,album).getJSONObject("selected_counts").getInt("skipped")); }
                else {
                    if(action.equals("retry")) api(connection,origin,"/__fixture/acquisition",new JSONObject().put("failNext",1).put("delaySeconds",2),"POST");
                    ui.choosePrefixed("fixture review song "+action+" (Live)");
                    if(action.equals("retry")) { awaitState(connection,origin,album,"partial"); assertEquals(1,job(connection,origin,album).getJSONObject("selected_counts").getInt("failed")); ui.choose("Try again"); }
                    awaitState(connection,origin,album,"completed");
                    var tracks=api(connection,origin,"/api/library",null,"GET").getJSONArray("tracks"); JSONObject acquired=null;
                    for(int i=0;i<tracks.length();i++) if(tracks.getJSONObject(i).optString("youtube_id").equals(video)) acquired=tracks.getJSONObject(i);
                    assertNotNull(acquired); assertEquals("fixture review album "+action,acquired.getString("album"));
                    assertEquals(originalId,ui.eval("window.__review.id")); assertEquals(originalKeys,ui.eval("JSON.stringify(window.__review.items.map(i=>i.key))"));
                    // Dismiss the sheet, then play the confirmed acquired source.
                    ui.dismiss();
                    ui.waitFor("document.querySelector('[data-app-outlet]').innerText.split('\\n').includes('Downloaded')",45);
                    ui.tap("Play");
                    ui.waitFor("window.__review?.id==="+JSONObject.quote(acquired.getString("id"))+" && window.__review.playing && window.__review.items[window.__review.index].source==='local'",45);
                }
            }
            if(action.equals("skip") || action.equals("cancel")) { assertEquals(originalId,ui.eval("window.__review.id")); assertEquals(originalKeys,ui.eval("JSON.stringify(window.__review.items.map(i=>i.key))")); }
            assertEquals("false",ui.eval("Array.from(document.querySelectorAll('audio')).some(a=>!a.paused)"));
        } finally {
            try {
                if(connection.cookieHeader(connection.getGeneration())!=null) {
                    var tracks=api(connection,origin,"/api/library",null,"GET").getJSONArray("tracks");
                    if(action.equals("choose") || action.equals("retry")) for(int i=0;i<tracks.length();i++) {var track=tracks.getJSONObject(i); if(track.optString("youtube_id").equals(video)) api(connection,origin,"/api/library/tracks/"+track.getString("id"),null,"DELETE");}
                    var saved=api(connection,origin,"/api/library/saved",null,"GET").getJSONArray("saved");
                    for(int i=0;i<saved.length();i++) {var entry=saved.getJSONObject(i); if(entry.getJSONArray("keys").toString().contains("deezer:"+(Integer.parseInt(album)+1000))) api(connection,origin,"/api/library/saved/toggle",new JSONObject().put("entry",entry),"POST");}
                    if(savedBefore!=null) api(connection,origin,"/api/library/saved/set",new JSONObject().put("entries",savedBefore).put("saved",true),"POST");
                    api(connection,origin,"/__fixture/acquisition",new JSONObject().put("failNext",0).put("delaySeconds",2),"POST");
                }
            } finally { connection.clearSession(true); }
        }
    }
}
