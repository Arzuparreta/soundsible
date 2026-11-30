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

/** Bookmarks are account-owned navigation; acquired songs and playlists do not change. */
@RunWith(AndroidJUnit4.class)
public class EntityBookmarksTest {
    private JSONObject get(EngineConnection connection,String origin,String path) throws Exception {
        try(var response=connection.getClient().newCall(new okhttp3.Request.Builder().url(origin+path).header("Cookie",connection.cookieHeader(connection.getGeneration())).build()).execute()){
            assertEquals(200,response.code());return new JSONObject(response.body().string());
        }
    }
    private boolean marked(EngineConnection connection,String origin,String kind,String name) throws Exception {
        var entries=get(connection,origin,"/api/library/saved-entities").getJSONArray("entities");
        for(int i=0;i<entries.length();i++){var entry=entries.getJSONObject(i);if(entry.getString("kind").equals(kind)&&entry.getString("name").equals(name))return true;}
        return false;
    }
    private void awaitMarked(EngineConnection connection,String origin,String kind,String name,boolean expected) throws Exception {
        long until=System.nanoTime()+TimeUnit.SECONDS.toNanos(20);
        while(marked(connection,origin,kind,name)!=expected){assertTrue(System.nanoTime()<until);Thread.sleep(100);}
    }
    /** Opens the held menu of an album or artist on its tab, reopening it if a list refresh closes it. */
    private void menu(SharedUi ui,String tab,String title,String action) throws Exception {
        ui.go(tab);
        for(int attempt=0;attempt<4;attempt++){
            ui.hold(title);
            long until=System.nanoTime()+TimeUnit.SECONDS.toNanos(5);
            while(System.nanoTime()<until&&!ui.check("__ui.item("+SharedUi.quote(action)+")"))Thread.sleep(100);
            if(ui.check("__ui.item("+SharedUi.quote(action)+")"))break;
            ui.dismiss();
        }
        ui.choose(action);
    }
    @Test public void httpBookmarks() throws Exception {run(InstrumentationRegistry.getArguments().getString("fixtureOrigin"));}
    @Test public void tlsBookmarks() throws Exception {run(InstrumentationRegistry.getArguments().getString("tlsOrigin"));}
    private void run(String origin) throws Exception {
        assumeNotNull(origin);var connection=EngineConnection.shared(InstrumentationRegistry.getInstrumentation().getTargetContext());connection.clearSession(true);
        try(var scenario=ActivityScenario.launch(MainActivity.class)){
            SharedUi ui=new SharedUi(scenario);
            ui.signIn(origin);var before=get(connection,origin,"/api/library");String playlists=before.getJSONObject("playlists").toString();int tracks=before.getJSONArray("tracks").length();String songs=get(connection,origin,"/api/library/saved").toString();
            menu(ui,"/albums","member album","Add to bookmarks");awaitMarked(connection,origin,"album","member album",true);
            scenario.recreate();ui.awaitPlayer();
            menu(ui,"/albums","member album","Remove from bookmarks");awaitMarked(connection,origin,"album","member album",false);
            menu(ui,"/artists","member artist","Add to bookmarks");awaitMarked(connection,origin,"artist","member artist",true);
            var after=get(connection,origin,"/api/library");assertEquals(tracks,after.getJSONArray("tracks").length());assertEquals(playlists,after.getJSONObject("playlists").toString());assertEquals(songs,get(connection,origin,"/api/library/saved").toString());
            ui.signOut();ui.login("owner","android-test");assertFalse(marked(connection,origin,"artist","member artist"));
            ui.signOut();ui.login("member","android-test");assertTrue(marked(connection,origin,"artist","member artist"));
            menu(ui,"/artists","member artist","Remove from bookmarks");awaitMarked(connection,origin,"artist","member artist",false);
            ui.eval("window.__bookmarkNative=null;Capacitor.Plugins.SoundsiblePlayback.state().then(s=>window.__bookmarkNative=s)");
            ui.waitFor("window.__bookmarkNative?.ready && window.__bookmarkNative.items.length===0");
            assertEquals("false",ui.eval("Array.from(document.querySelectorAll('audio')).some(a=>!a.paused)"));
        }finally{connection.clearSession(true);}
    }
}
