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

/** Packaged search -> explicit bookmark -> native preview -> Library, using real engine routes. */
@RunWith(AndroidJUnit4.class)
public class CatalogSearchTest {
    private JSONObject api(EngineConnection connection,String origin,String path,String body) throws Exception {
        okhttp3.Request.Builder request=new okhttp3.Request.Builder().url(origin+path);
        String cookie=connection.cookieHeader(connection.getGeneration());if(cookie!=null) request.header("Cookie",cookie);
        if(body!=null) request.post(okhttp3.RequestBody.create(body,okhttp3.MediaType.get("application/json")));
        if(path.startsWith("/__fixture/")) request.header("X-Android-Fixture","isolated");
        try(okhttp3.Response response=connection.getClient().newCall(request.build()).execute()) {assertEquals(200,response.code());return new JSONObject(response.body().string());}
    }
    private boolean saved(EngineConnection connection,String origin,String video) throws Exception {
        var entries=api(connection,origin,"/api/library/saved",null).getJSONArray("saved");
        for(int i=0;i<entries.length();i++) if(entries.getJSONObject(i).getJSONArray("keys").toString().contains("yt:"+video)) return true;
        return false;
    }
    private void awaitSaved(EngineConnection connection,String origin,String video,boolean expected) throws Exception {
        long until=System.nanoTime()+TimeUnit.SECONDS.toNanos(15);
        while(saved(connection,origin,video)!=expected) {assertTrue(System.nanoTime()<until);Thread.sleep(100);}
    }
    /** A search row's menu, once the row is no longer resolving. */
    private void menu(SharedUi ui,String title,String action) throws Exception {
        ui.waitFor("__ui.rowOf("+SharedUi.quote(title)+")&&__ui.rowOf("+SharedUi.quote(title)+").getAttribute('aria-busy')!=='true'",40);
        ui.rowMenu(title);ui.choosePrefixed(action);
    }
    @Test public void httpSearchAndExplicitSaved() throws Exception {run(InstrumentationRegistry.getArguments().getString("fixtureOrigin"));}
    @Test public void verifiedTlsSearchAndExplicitSaved() throws Exception {run(InstrumentationRegistry.getArguments().getString("tlsOrigin"));}
    private void run(String origin) throws Exception {
        assumeNotNull(origin);Context context=InstrumentationRegistry.getInstrumentation().getTargetContext();EngineConnection connection=EngineConnection.shared(context);connection.clearSession(true);
        try(ActivityScenario<MainActivity> scenario=ActivityScenario.launch(MainActivity.class)) {
            SharedUi ui=new SharedUi(scenario);
            ui.signIn(origin);int acquired=api(connection,origin,"/api/library",null).getJSONArray("tracks").length();
            ui.watchProgram("__catalog");ui.search("fixture");
            // The Songs tab lists every song result as a row, the top one included.
            ui.waitFor("document.body.innerText.includes('fixture direct song')",40);ui.tap("Songs");
            ui.waitFor("__ui.row('fixture direct song') && __ui.row('fixture resolved song')",40);
            assertEquals("true",ui.eval("document.body.innerText.includes('Some sources could not answer')"));
            ui.playRow("fixture direct song");
            ui.waitFor("window.__catalog?.id==='A1111111111' && window.__catalog.playing",40);
            assertEquals("false",ui.eval("Array.from(document.querySelectorAll('audio')).some(a=>!a.paused)"));
            menu(ui,"fixture direct song","Save to your library");awaitSaved(connection,origin,"A1111111111",true);
            menu(ui,"fixture direct song","Delete from library");ui.choose("Delete");
            awaitSaved(connection, origin, "A1111111111", false);
            menu(ui,"fixture resolved song","Save to your library");awaitSaved(connection,origin,"C1111111111",true);
            ui.playRow("fixture resolved song");
            ui.waitFor("window.__catalog?.id==='C1111111111' && window.__catalog.playing",40);
            ui.waitFor("__ui.rowOf('fixture resolved song')?.hasAttribute('data-now-playing')");
            assertEquals(acquired,api(connection,origin,"/api/library",null).getJSONArray("tracks").length());
            assertFalse(api(connection,origin,"/api/android-fixture/catalog-stats",null).getJSONArray("requests").toString().contains("/api/catalog/save"));
            api(connection,origin,"/__fixture/catalog","{\"status\":403}");
            ui.eval("__ui.type('[data-app-outlet] input[type=search]','fixture denied')");
            ui.waitFor("__ui.control('Retry')||document.querySelector('[data-app-outlet] [role=alert]')",40);
            api(connection,origin,"/__fixture/catalog","{\"status\":0}");
            ui.tap("Retry");
            ui.waitFor("document.body.innerText.includes('fixture direct song')",40);
            ui.signOut();ui.login("owner","android-test");assertFalse(saved(connection,origin,"C1111111111"));
            ui.waitFor("window.__catalog?.items.length===0");
            ui.go("/songs");
            assertEquals("false",ui.eval("document.body.innerText.includes('fixture resolved song')"));
            ui.signOut();ui.login("member","android-test");ui.go("/songs");ui.playRow("fixture resolved song");
            ui.waitFor("window.__catalog?.id==='C1111111111' && window.__catalog.playing",40);
            api(connection,origin,"/api/library/saved/set","{\"entries\":[{\"title\":\"fixture resolved song\",\"keys\":[\"yt:C1111111111\"]}],\"saved\":false}");
        } finally {
            if(!connection.getOrigin().isEmpty()) {api(connection,origin,"/__fixture/catalog","{\"status\":0}");if(connection.cookieHeader(connection.getGeneration())!=null) api(connection,origin,"/api/library/saved/set","{\"entries\":[{\"title\":\"fixture\",\"keys\":[\"yt:A1111111111\"]},{\"title\":\"fixture\",\"keys\":[\"yt:C1111111111\"]}],\"saved\":false}");}
            connection.clearSession(true);
        }
    }
}
