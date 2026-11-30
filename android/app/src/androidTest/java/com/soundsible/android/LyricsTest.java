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

/** Cached real engine lyrics, shared Solid panel, authoritative native seek and account teardown. */
@RunWith(AndroidJUnit4.class)
public class LyricsTest {
    @Test public void httpLyrics() throws Exception {run(InstrumentationRegistry.getArguments().getString("fixtureOrigin"));}
    @Test public void tlsLyrics() throws Exception {run(InstrumentationRegistry.getArguments().getString("tlsOrigin"));}
    private void run(String origin) throws Exception {
        assumeNotNull(origin);var connection=EngineConnection.shared(InstrumentationRegistry.getInstrumentation().getTargetContext());connection.clearSession(true);
        try(var scenario=ActivityScenario.launch(MainActivity.class)){
            SharedUi ui=new SharedUi(scenario);
            ui.signIn(origin);
            ui.go("/songs");ui.watchProgram("__lyricsState");ui.playRow("member private song");
            ui.waitFor("window.__lyricsState?.playing && window.__lyricsState?.ready",40);
            ui.tap("Pause");ui.waitFor("!window.__lyricsState.playWhenReady");
            String token=ui.eval("window.__lyricsState.queueToken"),keys=ui.eval("JSON.stringify(window.__lyricsState.items.map(i=>i.key))");
            ui.openPlayer();ui.tapInPlayer("Lyrics");
            String line="Array.from(document.querySelectorAll('[data-player-surface-open] button[data-line]')).find(b=>__ui.text(b)==='member second line')";
            ui.waitFor(line,40);ui.eval(line+".click()");
            ui.waitFor("Math.abs(window.__lyricsState.positionMs-20000)<1000 && document.querySelector('[data-player-surface-open] [data-line=\"1\"]')?.getAttribute('aria-current')==='true'");
            assertEquals(token,ui.eval("window.__lyricsState.queueToken"));assertEquals(keys,ui.eval("JSON.stringify(window.__lyricsState.items.map(i=>i.key))"));assertEquals("true",ui.eval("!window.__lyricsState.playWhenReady"));assertEquals("false",ui.eval("Array.from(document.querySelectorAll('audio')).some(a=>!a.paused)"));
            ui.closePlayer();
            ui.playRow("member saved song");
            ui.waitFor("window.__lyricsState?.id==='B1111111111' && window.__lyricsState.playing && window.__lyricsState.ready",40);
            ui.openPlayer();ui.tapInPlayer("Lyrics");
            // A preview has unsynchronised words: shown as text, no lines to seek with.
            ui.waitFor(ui.player()+".innerText.includes('member preview words')",40);
            assertEquals("false",ui.eval("!!document.querySelector('[data-player-surface-open] [data-line]')"));
            assertEquals("false",ui.eval("Array.from(document.querySelectorAll('audio')).some(a=>!a.paused)"));
            ui.closePlayer();
            ui.signOut();
        }finally{connection.clearSession(true);}
    }
}
