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

/** Real Core entity routes and bulk saves, with one native playback owner. */
@RunWith(AndroidJUnit4.class)
public class CollectionProfileTest {
    private JSONObject api(EngineConnection connection,String origin,String path) throws Exception {
        okhttp3.Request.Builder request=new okhttp3.Request.Builder().url(origin+path);
        String cookie=connection.cookieHeader(connection.getGeneration()); if(cookie!=null) request.header("Cookie",cookie);
        try(okhttp3.Response response=connection.getClient().newCall(request.build()).execute()) {
            assertEquals(200,response.code()); return new JSONObject(response.body().string());
        }
    }
    private void mutate(EngineConnection connection,String origin,String path,JSONObject body,String method) throws Exception {
        var request=new okhttp3.Request.Builder().url(origin+path);
        String cookie=connection.cookieHeader(connection.getGeneration()); if(cookie!=null) request.header("Cookie",cookie);
        request.method(method,body==null?null:okhttp3.RequestBody.create(body.toString(),okhttp3.MediaType.get("application/json")));
        try(var response=connection.getClient().newCall(request.build()).execute()) { assertEquals(200,response.code()); }
    }
    @Test public void httpCollectionAcquisition() throws Exception {run(InstrumentationRegistry.getArguments().getString("fixtureOrigin"),true);}
    @Test public void verifiedTlsCollectionAcquisition() throws Exception {run(InstrumentationRegistry.getArguments().getString("tlsOrigin"),true);}
    @Test public void httpCollectionProfile() throws Exception {run(InstrumentationRegistry.getArguments().getString("fixtureOrigin"),false);}
    @Test public void verifiedTlsCollectionProfile() throws Exception {run(InstrumentationRegistry.getArguments().getString("tlsOrigin"),false);}
    private void run(String origin,boolean acquire) throws Exception {
        assumeNotNull(origin); Context context=InstrumentationRegistry.getInstrumentation().getTargetContext();
        EngineConnection connection=EngineConnection.shared(context); connection.clearSession(true); org.json.JSONArray savedBefore=null;
        try(ActivityScenario<MainActivity> scenario=ActivityScenario.launch(MainActivity.class)) {
            SharedUi ui=new SharedUi(scenario);
            ui.signIn(origin);
            savedBefore=api(connection,origin,"/api/library/saved").getJSONArray("saved");
            int acquired=api(connection,origin,"/api/library").getJSONArray("tracks").length();
            ui.watchProgram("__collection");
            ui.search("fixture collection");
            ui.waitFor("document.body.innerText.includes('fixture collection artist')",40);ui.tap("Artists");
            String artist="(__ui.row('fixture collection artist')??__ui.prefixed('fixture collection artist'))";
            ui.waitFor(artist,40);
            ui.eval(artist+".click()");
            ui.waitFor("location.hash.startsWith('#/artist/') && __ui.row('fixture resolved song')",40);
            ui.tapPrefixed("fixture collection album");
            ui.waitFor("location.hash.startsWith('#/album/fixture%20collection%20album') && __ui.row('fixture resolved song')",40);
            ui.tap("Play"); ui.waitFor("window.__collection?.id==='C1111111111' && window.__collection.playing",40);
            assertEquals("false",ui.eval("Array.from(document.querySelectorAll('audio')).some(a=>!a.paused)"));
            String album="fixture collection album";
            ui.entityOptions(album); ui.choose("Add all songs");
            // Confirm the explicit song action; the entity bookmark remains separate.
            ui.choose("Add all songs");
            long until=System.nanoTime()+TimeUnit.SECONDS.toNanos(15); boolean saved=false;
            while(System.nanoTime()<until) {
                var entries=api(connection,origin,"/api/library/saved").getJSONArray("saved");
                for(int i=0;i<entries.length();i++) if(entries.getJSONObject(i).getJSONArray("keys").toString().contains("deezer:900001")) saved=true;
                if(saved) break; Thread.sleep(100);
            }
            assertTrue(saved); assertEquals(acquired,api(connection,origin,"/api/library").getJSONArray("tracks").length());
            assertEquals("true",ui.eval("window.__collection?.playing && window.__collection.id==='C1111111111'"));
            if(acquire) {
                String occurrences=ui.eval("JSON.stringify(window.__collection.items.map(i=>i.key))");
                ui.waitFor("!__ui.menus().length");
                // The menu is drawn with the download disabled while "Add all songs" is still saving.
                long enabledUntil=System.nanoTime()+TimeUnit.SECONDS.toNanos(30);
                while(true) {
                    ui.entityOptions(album); ui.waitFor("__ui.item('Download the album')");
                    if("true".equals(ui.eval("!__ui.item('Download the album').disabled"))) break;
                    assertTrue("Download the album stayed disabled",System.nanoTime()<enabledUntil);
                    ui.dismiss(); ui.waitFor("!__ui.menus().length"); Thread.sleep(250);
                }
                ui.choose("Download the album");
                String acquiredId=null; JSONObject acquiredTrack=null;
                long downloadUntil=System.nanoTime()+TimeUnit.SECONDS.toNanos(90);
                while(System.nanoTime()<downloadUntil && acquiredId==null) {
                    var tracks=api(connection,origin,"/api/library").getJSONArray("tracks");
                    for(int i=0;i<tracks.length();i++) {var track=tracks.getJSONObject(i); if(track.optString("youtube_id").equals("C1111111111")) { acquiredId=track.getString("id"); acquiredTrack=track; }}
                    if(acquiredId==null) Thread.sleep(200);
                }
                assertNotNull("Collection must produce a real acquired source",acquiredId);
                assertEquals("fixture collection album",acquiredTrack.getString("album"));
                assertEquals(1,acquiredTrack.getInt("track_number"));
                assertEquals(occurrences,ui.eval("JSON.stringify(window.__collection.items.map(i=>i.key))"));
                assertEquals("true",ui.eval("window.__collection.id==='C1111111111' && window.__collection.playing"));
                ui.waitFor("document.querySelector('[data-app-outlet]').innerText.split('\\n').includes('Downloaded')",45);
                ui.tap("Play");
                ui.waitFor("window.__collection?.id==="+JSONObject.quote(acquiredId)+" && window.__collection.playing && window.__collection.items[window.__collection.index].source==='local'",45);
                assertEquals("false",ui.eval("Array.from(document.querySelectorAll('audio')).some(a=>!a.paused)"));
            }
            ui.tap("Back");
            ui.waitFor("location.hash.startsWith('#/artist/')");
            ui.tap("Back");
            ui.waitFor("location.hash.startsWith('#/search')");
            assertEquals(JSONObject.quote("fixture collection"),ui.eval("document.querySelector('[data-app-outlet] input[type=search]').value"));
        } finally {
            try {
                if(connection.cookieHeader(connection.getGeneration())!=null) {
                    var tracks=api(connection,origin,"/api/library").getJSONArray("tracks");
                    for(int i=0;i<tracks.length();i++) {var track=tracks.getJSONObject(i); if(track.optString("youtube_id").equals("C1111111111")) mutate(connection,origin,"/api/library/tracks/"+track.getString("id"),null,"DELETE");}
                    var savedNow=api(connection,origin,"/api/library/saved").getJSONArray("saved");
                    for(int i=0;i<savedNow.length();i++) {
                        var entry=savedNow.getJSONObject(i); boolean existed=false;
                        if(savedBefore!=null) for(int j=0;j<savedBefore.length();j++) if(savedBefore.getJSONObject(j).getJSONArray("keys").toString().equals(entry.getJSONArray("keys").toString())) existed=true;
                        if(!existed && (entry.getJSONArray("keys").toString().contains("deezer:900001") || entry.getJSONArray("keys").toString().contains("yt:C1111111111")))
                            mutate(connection,origin,"/api/library/saved/toggle",new JSONObject().put("entry",entry),"POST");
                    }
                    if(savedBefore!=null) mutate(connection,origin,"/api/library/saved/set",new JSONObject().put("entries",savedBefore).put("saved",true),"POST");
                }
            } finally { connection.clearSession(true); }
        }
    }
}
