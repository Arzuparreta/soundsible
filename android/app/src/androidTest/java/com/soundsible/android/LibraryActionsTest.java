package com.soundsible.android;

import static org.junit.Assert.*;
import static org.junit.Assume.assumeNotNull;
import androidx.test.core.app.ActivityScenario;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;
import java.util.concurrent.TimeUnit;

@RunWith(AndroidJUnit4.class)
public class LibraryActionsTest {
    private JSONObject api(EngineConnection connection,String origin,String path) throws Exception {
        try(var response=connection.getClient().newCall(new okhttp3.Request.Builder().url(origin+path).header("Cookie",connection.cookieHeader(connection.getGeneration())).build()).execute()){
            assertEquals(200,response.code());return new JSONObject(response.body().string());
        }
    }
    @Test public void httpLibraryActions() throws Exception {run(InstrumentationRegistry.getArguments().getString("fixtureOrigin"));}
    @Test public void tlsLibraryActions() throws Exception {run(InstrumentationRegistry.getArguments().getString("tlsOrigin"));}
    private void run(String origin) throws Exception {
        assumeNotNull(origin);var connection=EngineConnection.shared(InstrumentationRegistry.getInstrumentation().getTargetContext());connection.clearSession(true);
        try(var scenario=ActivityScenario.launch(MainActivity.class)){
            SharedUi ui=new SharedUi(scenario);
            ui.signIn(origin);
            ui.go("/songs");ui.rowMenu("member private song");ui.choose("Add to favourites");
            ui.waitFor("__ui.rowOf('member private song')?.querySelector('[data-row-favourite]')");
            ui.go("/favourites");ui.reveal("member private song");
            ui.rowMenu("member private song");ui.choose("Remove from favourites");
            ui.waitFor("!__ui.row('member private song')");
            ui.go("/songs");ui.rowMenu("member private song");ui.choose("Add to playlist");
            ui.choose("New playlist");
            ui.waitFor("document.querySelector('input[placeholder=\"Playlist name\"]')");
            ui.eval("__ui.type('input[placeholder=\"Playlist name\"]','Android confirmed playlist')");ui.choose("Create");
            long until=System.nanoTime()+TimeUnit.SECONDS.toNanos(15);
            while(api(connection,origin,"/api/library").getJSONObject("playlists").optJSONArray("Android confirmed playlist")==null||api(connection,origin,"/api/library").getJSONObject("playlists").getJSONArray("Android confirmed playlist").length()==0){assertTrue(System.nanoTime()<until);Thread.sleep(100);}
            var ids=api(connection,origin,"/api/library").getJSONObject("playlists").getJSONArray("Android confirmed playlist");
            assertEquals(1,ids.length());assertEquals("member-track",ids.getString(0));
            assertEquals("false",ui.eval("Array.from(document.querySelectorAll('audio')).some(a=>!a.paused)"));
            ui.signOut();ui.login("owner","android-test");
            ui.go("/songs");ui.reveal("owner private song");
            assertFalse(api(connection,origin,"/api/library").getJSONObject("playlists").has("Android confirmed playlist"));
        }finally{connection.clearSession(true);}
    }
}
