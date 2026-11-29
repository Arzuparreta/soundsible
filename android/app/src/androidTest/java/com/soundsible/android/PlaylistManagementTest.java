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

@RunWith(AndroidJUnit4.class)
public class PlaylistManagementTest {
    private JSONObject api(EngineConnection connection,String origin,String path,String body) throws Exception {
        var request=new okhttp3.Request.Builder().url(origin+path).header("Cookie",connection.cookieHeader(connection.getGeneration()));
        if(body!=null)request.post(okhttp3.RequestBody.create(body,okhttp3.MediaType.get("application/json")));
        try(var response=connection.getClient().newCall(request.build()).execute()){assertEquals(200,response.code());return new JSONObject(response.body().string());}
    }
    /** The menu of one of several rows with the same title, by position. */
    private void rowMenu(SharedUi ui,String title,int index,String action) throws Exception {
        String rows="__ui.rows().filter(r=>__ui.text(r.querySelector('[data-row-main]'))==="+SharedUi.quote(title)+")";
        ui.waitFor(rows+".length>"+index);
        ui.eval(rows+"["+index+"].querySelector('[data-row-menu]').click()");
        ui.choose(action);
    }
    private void prompt(SharedUi ui,String value) throws Exception {
        String field="__ui.menus().map(m=>m.querySelector('input:not([type=search])')).find(Boolean)";
        ui.waitFor(field);
        ui.eval("(()=>{const e="+field+";const set=Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set;set.call(e,"+SharedUi.quote(value)+");e.dispatchEvent(new Event('input',{bubbles:true}));e.form?e.form.requestSubmit():null})()");
    }
    private int count(SharedUi ui,String title) throws Exception {
        return Integer.parseInt(ui.eval("__ui.rows().filter(r=>__ui.text(r.querySelector('[data-row-main]'))==="+SharedUi.quote(title)+").length"));
    }
    private void awaitIds(EngineConnection connection,String origin,String name,String expected) throws Exception {
        long until=System.nanoTime()+TimeUnit.SECONDS.toNanos(20);
        while(true){String actual=String.valueOf(api(connection,origin,"/api/library",null).getJSONObject("playlists").optJSONArray(name));if(actual.equals(expected))return;assertTrue("Expected "+expected+" but server holds "+actual,System.nanoTime()<until);Thread.sleep(100);}
    }
    @Test public void httpManagement() throws Exception {run(InstrumentationRegistry.getArguments().getString("fixtureOrigin"));}
    @Test public void tlsManagement() throws Exception {run(InstrumentationRegistry.getArguments().getString("tlsOrigin"));}
    private void run(String origin) throws Exception {
        assumeNotNull(origin);var connection=EngineConnection.shared(InstrumentationRegistry.getInstrumentation().getTargetContext());connection.clearSession(true);
        try(var scenario=ActivityScenario.launch(MainActivity.class)){
            SharedUi ui=new SharedUi(scenario);
            ui.signIn(origin);
            ui.eval("window.__collectionHeader=null;Capacitor.Plugins.SoundsibleEngine.request({generation:"+connection.getGeneration()+",id:'playlist-capability',path:'/api/library',method:'GET',headers:{},timeoutMs:15000}).then(r=>window.__collectionHeader=r.headers['X-Soundsible-Collection']||'missing')");
            ui.waitFor("window.__collectionHeader==='true'");
            // This test owns its preview descriptor; other acceptance cases may
            // have acquired and relabelled the shared fixture's saved song.
            var admission=api(connection,origin,"/api/library/playlists/member%20playlist/tracks",new JSONObject().put("entry",new JSONObject()
                .put("keys",new JSONArray().put("yt:M1111111111")).put("title","Managed preview").put("artist","member artist")).toString());
            String previewId=admission.getString("item_id");
            assertNotEquals("M1111111111",previewId);
            String afterRemoval=new JSONArray().put("member-track").put(previewId).toString();
            String afterMove=new JSONArray().put(previewId).put("member-track").toString();
            // Settings → Library → Reload picks up the change made behind the player's back.
            ui.settings("library");ui.tap("Reload");
            ui.go("/playlists/member%20playlist");
            ui.waitFor("__ui.rows().filter(r=>__ui.text(r.querySelector('[data-row-main]'))==='member private song').length===2 && __ui.row('Managed preview')",45);
            ui.tap("Filter this list");ui.waitFor("document.querySelector('input[type=search][aria-label=\"Filter this list\"]')");
            ui.eval("__ui.type('input[type=search][aria-label=\"Filter this list\"]','private')");
            ui.waitFor("!__ui.row('Managed preview')");
            rowMenu(ui,"member private song",1,"Remove from playlist");awaitIds(connection,origin,"member playlist",afterRemoval);
            ui.waitFor("__ui.rows().filter(r=>__ui.text(r.querySelector('[data-row-main]'))==='member private song').length===1");
            ui.eval("__ui.type('input[type=search][aria-label=\"Filter this list\"]','')");
            ui.waitFor("__ui.row('Managed preview')");
            ui.tap("Playlist options");ui.choose("Edit");
            ui.tap("Move down: member private song");awaitIds(connection,origin,"member playlist",afterMove);
            ui.tap("Done");
            // Server acknowledgement precedes the refreshed UI. Observe the new order
            // before capturing the next conditional edit, including under TLS latency.
            ui.waitFor("__ui.text(__ui.rows()[0]?.querySelector('[data-row-main]'))==='Managed preview'");
            ui.tap("Playlist options");ui.choose("Change cover");ui.choose("member private song");ui.waitFor("!__ui.menus().length");
            long until=System.nanoTime()+TimeUnit.SECONDS.toNanos(15);
            while(!"member-track".equals(api(connection,origin,"/api/library",null).getJSONObject("settings").optJSONObject("playlist_covers")==null?null:api(connection,origin,"/api/library",null).getJSONObject("settings").getJSONObject("playlist_covers").optString("member playlist"))){assertTrue(System.nanoTime()<until);Thread.sleep(100);}
            ui.tap("Playlist options");ui.choose("Rename");prompt(ui,"Managed playlist");
            ui.waitFor("decodeURIComponent(location.hash)==='#/playlists/Managed playlist'",45);
            ui.tap("Playlist options");ui.choose("Duplicate");
            awaitIds(connection,origin,"Managed playlist (copy)",afterMove);
            ui.go("/playlists");ui.waitFor("__ui.prefixed('Managed playlist (copy)')");
            ui.tap("Edit");
            // Move the last playlist up one place, as the list's own arrows do.
            String ups="Array.from(document.querySelectorAll('button[aria-label^=\"Move up: \"]'))";
            int last=Integer.parseInt(ui.eval(ups+".length"))-1;
            assertTrue("Two playlists to reorder",last>0);
            String moving=new org.json.JSONTokener(ui.eval(ups+"["+last+"].getAttribute('aria-label').slice(9)")).nextValue().toString();
            String preceding=new org.json.JSONTokener(ui.eval(ups+"["+(last-1)+"].getAttribute('aria-label').slice(9)")).nextValue().toString();
            ui.tap("Move up: "+moving);
            ui.waitFor(ups+"["+(last-1)+"]?.getAttribute('aria-label')==="+SharedUi.quote("Move up: "+moving));
            until=System.nanoTime()+TimeUnit.SECONDS.toNanos(15);
            while(true){var order=api(connection,origin,"/api/library",null).getJSONObject("settings").optJSONArray("playlist_order");if(order!=null&&order.length()>last&&moving.equals(order.getString(last-1))){assertEquals(preceding,order.getString(last));break;}assertTrue("Playlist order not stored",System.nanoTime()<until);Thread.sleep(100);}
            ui.tap("Done");
            ui.tap("Playlist options: Managed playlist (copy)");ui.choose("Delete playlist");ui.choose("Delete");
            ui.waitFor("!__ui.prefixed('Managed playlist (copy)')");
            var library=api(connection,origin,"/api/library",null);assertFalse(library.getJSONObject("playlists").has("Managed playlist (copy)"));assertTrue(library.getJSONArray("tracks").length()>0);
            assertEquals("false",ui.eval("Array.from(document.querySelectorAll('audio')).some(a=>!a.paused)"));
        }finally{connection.clearSession(true);}
    }
}
