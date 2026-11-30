package com.soundsible.android;

import static org.junit.Assert.*;
import static org.junit.Assume.assumeNotNull;
import androidx.test.core.app.ActivityScenario;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import java.util.concurrent.TimeUnit;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;

/** Actual account learning, reset cancellation/effect and stable native programme. */
@RunWith(AndroidJUnit4.class)
public class RecommendationSettingsTest {
    private JSONObject api(EngineConnection connection,String origin,String path,JSONObject body,String method) throws Exception {
        var request=new okhttp3.Request.Builder().url(origin+path); String cookie=connection.cookieHeader(connection.getGeneration()); if(cookie!=null)request.header("Cookie",cookie);
        if(path.startsWith("/__fixture/"))request.header("X-Android-Fixture","isolated");
        if(!method.equals("GET"))request.method(method,okhttp3.RequestBody.create(body.toString(),okhttp3.MediaType.get("application/json")));
        try(var response=connection.getClient().newCall(request.build()).execute()){assertEquals(path,200,response.code());return new JSONObject(response.body().string());}
    }
    private JSONObject state(EngineConnection connection,String origin,String account) throws Exception {return api(connection,origin,"/__fixture/discovery-state",new JSONObject().put("account",account),"POST");}
    private int resets(JSONObject value) throws Exception {int n=0;var rows=value.getJSONArray("requests");for(int i=0;i<rows.length();i++)if(rows.getJSONObject(i).getString("method").equals("DELETE"))n++;return n;}
    private static final String LEARN="document.querySelector('[role=switch][aria-label=\"Learn from my activity\"]')";
    private void open(SharedUi ui) throws Exception { ui.settings("playback"); ui.waitFor(LEARN); }
    @Test public void httpRecommendationSettings() throws Exception {run(InstrumentationRegistry.getArguments().getString("fixtureOrigin"));}
    @Test public void tlsRecommendationSettings() throws Exception {run(InstrumentationRegistry.getArguments().getString("tlsOrigin"));}
    private void run(String origin) throws Exception {
        assumeNotNull(origin);var connection=EngineConnection.shared(InstrumentationRegistry.getInstrumentation().getTargetContext());connection.clearSession(true);
        boolean original=true;
        try(var scenario=ActivityScenario.launch(MainActivity.class)) {
            SharedUi ui=new SharedUi(scenario);
            ui.signIn(origin);
            original=api(connection,origin,"/api/discovery/settings",null,"GET").getBoolean("learning_enabled");assertTrue(original);
            for(String account:new String[]{"member","owner"})assertTrue(api(connection,origin,"/__fixture/discovery-seed",new JSONObject().put("account",account),"POST").getBoolean("recorded"));
            JSONObject seeded=state(connection,origin,"member"), owner=state(connection,origin,"owner");assertTrue(seeded.getInt("signals")>0);assertTrue(owner.getInt("signals")>0);
            ui.go("/songs");ui.watchProgram("__recommendation");ui.playRow("member private song");
            ui.waitFor("window.__recommendation?.playing",45);ui.tap("Pause");ui.waitFor("!window.__recommendation.playWhenReady");
            String program=ui.eval("window.__recommendation.programToken"),keys=ui.eval("JSON.stringify(window.__recommendation.items.map(i=>i.key))"),cookie=connection.cookieHeader(connection.getGeneration());
            open(ui);ui.eval(LEARN+".click()");
            ui.waitFor(LEARN+".getAttribute('aria-checked')==='false'");
            long until=System.nanoTime()+TimeUnit.SECONDS.toNanos(15);
            while(api(connection,origin,"/api/discovery/settings",null,"GET").getBoolean("learning_enabled")){assertTrue(System.nanoTime()<until);Thread.sleep(100);}
            assertTrue(state(connection,origin,"owner").getJSONObject("settings").getBoolean("learning_enabled"));
            assertFalse(api(connection,origin,"/api/discovery/events",new JSONObject().put("event","music_saved_to_library").put("payload",new JSONObject().put("title","fixture disabled activity").put("artist","fixture learning artist")),"POST").getBoolean("recorded"));
            int before=resets(state(connection,origin,"member"));
            ui.tap("Reset recommendation learning");ui.choose("Cancel");ui.waitFor("!__ui.menus().length");
            assertEquals(before,resets(state(connection,origin,"member")));assertEquals(seeded.getInt("signals"),state(connection,origin,"member").getInt("signals"));
            ui.tap("Reset recommendation learning");ui.choosePrefixed("Reset");
            ui.waitFor("document.body.innerText.includes('Recommendation learning reset')");
            JSONObject cleared=state(connection,origin,"member");assertEquals(before+1,resets(cleared));assertEquals(0,cleared.getInt("signals"));assertEquals(0,cleared.getInt("events"));assertEquals(owner.getInt("signals"),state(connection,origin,"owner").getInt("signals"));
            assertEquals(program,ui.eval("window.__recommendation.programToken"));assertEquals(keys,ui.eval("JSON.stringify(window.__recommendation.items.map(i=>i.key))"));assertTrue(cookie!=null&&cookie.equals(connection.cookieHeader(connection.getGeneration())));
            scenario.recreate();ui.awaitPlayer();open(ui);
            assertEquals("\"false\"",ui.eval(LEARN+".getAttribute('aria-checked')"));
            api(connection,origin,"/__fixture/connection-failure",new JSONObject().put("enabled",true).put("status",503),"POST");
            ui.settings("account");ui.settings("playback");
            ui.waitFor("__ui.control('Retry')&&!"+LEARN,45);
            api(connection,origin,"/__fixture/connection-failure",new JSONObject().put("enabled",false),"POST");ui.tap("Retry");
            ui.waitFor(LEARN+"?.getAttribute('aria-checked')==='false'",45);
            assertEquals("false",ui.eval("Array.from(document.querySelectorAll('audio')).some(a=>!a.paused)"));
        } finally {try {api(connection,origin,"/__fixture/connection-failure",new JSONObject().put("enabled",false),"POST");if(connection.cookieHeader(connection.getGeneration())!=null)api(connection,origin,"/api/discovery/settings",new JSONObject().put("learning_enabled",original),"PATCH");}finally{connection.clearSession(true);}}
    }
}
