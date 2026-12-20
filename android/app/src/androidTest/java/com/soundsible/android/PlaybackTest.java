package com.soundsible.android;

import static org.junit.Assert.*;
import static org.junit.Assume.assumeNotNull;

import android.content.ComponentName;
import android.content.Context;
import androidx.media3.common.Player;
import androidx.media3.session.MediaController;
import androidx.media3.session.SessionToken;
import androidx.test.core.app.ActivityScenario;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;

/** Packaged Solid click -> native service -> real authenticated WAV. */
@androidx.annotation.OptIn(markerClass = androidx.media3.common.util.UnstableApi.class)
@RunWith(AndroidJUnit4.class)
public class PlaybackTest {
    private void waitFor(StartupTest web, ActivityScenario<MainActivity> scenario, String condition) throws Exception {
        long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(30);
        while (System.nanoTime() < deadline) {
            if ("true".equals(web.evaluate(scenario, "(window.__pbTimer??=setInterval(()=>window.Capacitor?.Plugins.SoundsiblePlayback.state().then(s=>window.__pb=s),100),true)&&(" + condition + ")"))) return;
            Thread.sleep(100);
        }
        fail("Condition failed: " + condition + ": " + web.evaluate(scenario, "document.body.innerText"));
    }
    @Test public void nativeProgramSurvivesActivityAndAcceptsMediaCommands() throws Exception {
        runProgram(InstrumentationRegistry.getArguments().getString("fixtureOrigin"));
    }
    @Test public void verifiedTlsProgram() throws Exception {
        runProgram(InstrumentationRegistry.getArguments().getString("tlsOrigin"));
    }
    @Test public void oversizedQueueKeepsSelectedOccurrenceAndRefillsWithNativePlayback() throws Exception {
        String origin = InstrumentationRegistry.getArguments().getString("fixtureOrigin");
        assumeNotNull(origin);
        var connection = EngineConnection.shared(InstrumentationRegistry.getInstrumentation().getTargetContext());
        connection.clearSession(true);
        StartupTest web = new StartupTest();
        try (ActivityScenario<MainActivity> scenario = ActivityScenario.launch(MainActivity.class)) {
            web.awaitReady(scenario);
            web.evaluate(scenario, "document.querySelector('input[type=url]').value=" + JSONObject.quote(origin) + ";document.querySelector('input[type=url]').dispatchEvent(new Event('input',{bubbles:true}));document.querySelector('form').requestSubmit()");
            waitFor(web, scenario, "!!document.querySelector('input[type=password]')");
            web.evaluate(scenario, "document.querySelector('input[autocomplete=username]').value='member';document.querySelector('input[type=password]').value='android-test';document.querySelector('input[type=password]').form.requestSubmit()");
            new SharedUi(scenario).awaitPlayer();
            web.evaluate(scenario, """
                window.__bridge = Capacitor.Plugins.SoundsiblePlayback;
                window.__bridge.state().then(state => {
                  const tracks = Array.from({ length: 1001 }, (_, i) => ({ id: 'member-track', source: 'local', title: 'Occurrence ' + i, artist: 'Fixture' }));
                  return window.__bridge.command({ action: 'queue', tracks, index: 500, generation: state.generation });
                }).then(state => window.__opening = state);
                """);
            waitFor(web, scenario, "window.__opening?.items[window.__opening.index]?.title === 'Occurrence 500'");
            web.evaluate(scenario, """
                const s = window.__opening;
                const index = s.items.length - 1;
                window.__expected = 'Occurrence ' + (Number(s.items[index].title.split(' ').at(-1)) + 1);
                // Events carry items only when the queue changed; keep the last ones, as playback.ts does.
                window.__bridge.addListener('playbackState', state => window.__refilled = state.items ? state : { ...state, items: window.__refilled?.items ?? [] })
                  .then(() => window.__bridge.command({ action: 'select', index, key: s.items[index].key, queueToken: s.queueToken, generation: s.generation }));
                """);
            waitFor(web, scenario, """
                window.__refilled?.programToken === window.__opening.programToken &&
                window.__refilled.items.some(item => item.title === window.__expected) &&
                window.__refilled.playing
                """);
        } finally { connection.clearSession(true); }
    }
    private void audioFailure(EngineConnection connection, String origin, int status) throws Exception {
        try (okhttp3.Response response = connection.getClient().newCall(new okhttp3.Request.Builder().url(origin + "/__fixture/audio-failure")
            .header("X-Android-Fixture", "isolated").post(okhttp3.RequestBody.create("{\"account\":\"member\",\"status\":" + status + "}", okhttp3.MediaType.get("application/json"))).build()).execute()) { assertEquals(200, response.code()); }
    }
    private void connectionFailure(EngineConnection connection, String origin, String action, boolean enabled) throws Exception {
        try (okhttp3.Response response = connection.getClient().newCall(new okhttp3.Request.Builder().url(origin + "/__fixture/" + action)
            .header("X-Android-Fixture", "isolated").post(okhttp3.RequestBody.create("{\"account\":\"member\",\"enabled\":" + enabled + "}", okhttp3.MediaType.get("application/json"))).build()).execute()) { assertEquals(200, response.code()); }
    }
    private void apiPermissionFailure(EngineConnection connection, String origin) throws Exception {
        try (okhttp3.Response response = connection.getClient().newCall(new okhttp3.Request.Builder().url(origin + "/__fixture/connection-failure")
            .header("X-Android-Fixture", "isolated").post(okhttp3.RequestBody.create("{\"enabled\":true,\"status\":403}", okhttp3.MediaType.get("application/json"))).build()).execute()) { assertEquals(200, response.code()); }
    }
    private int streamRequests(EngineConnection connection, String origin) throws Exception {
        try (okhttp3.Response response = connection.getClient().newCall(new okhttp3.Request.Builder().url(origin + "/api/android-fixture/audio-stats")
            .header("Cookie", connection.cookieHeader(connection.getGeneration())).build()).execute()) { assertEquals(200, response.code()); return new JSONObject(response.body().string()).getInt("total"); }
    }
    private void artworkMode(EngineConnection connection, String origin, String mode) throws Exception {
        try (okhttp3.Response response = connection.getClient().newCall(new okhttp3.Request.Builder().url(origin + "/__fixture/artwork")
            .header("X-Android-Fixture", "isolated").post(okhttp3.RequestBody.create("{\"mode\":\"" + mode + "\"}", okhttp3.MediaType.get("application/json"))).build()).execute()) { assertEquals(200, response.code()); }
    }
    private void awaitPlaying(MediaController controller) throws Exception {
        long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(30);
        java.util.concurrent.atomic.AtomicBoolean playing = new java.util.concurrent.atomic.AtomicBoolean();
        while (System.nanoTime() < deadline) {
            InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> playing.set(controller.isPlaying()));
            if (playing.get()) return;
            Thread.sleep(100);
        }
        fail("Native playback did not become ready and playing");
    }
    private void runProgram(String origin) throws Exception {
        assumeNotNull(origin);
        Context context = InstrumentationRegistry.getInstrumentation().getTargetContext();
        EngineConnection connection = EngineConnection.shared(context);
        connection.clearSession(true);
        StartupTest web = new StartupTest();
        try (ActivityScenario<MainActivity> scenario = ActivityScenario.launch(MainActivity.class)) {
            web.awaitReady(scenario);
            SharedUi ui = new SharedUi(scenario);
            web.evaluate(scenario, "localStorage.setItem('lang','en')"); scenario.recreate(); web.awaitReady(scenario);
            ui.connect(origin); ui.login("member", "android-test");
            ui.go("/playlists"); ui.tapPrefixed("member playlist");
            ui.waitFor("__ui.rowsNamed('member private song').length===2");
            ui.eval("__ui.rowsNamed('member private song')[1].querySelector('[data-row-main]').click()");
            waitFor(web, scenario, "!!document.querySelector('[data-omni-player] button[aria-label=Pause]')");
            assertEquals("false", web.evaluate(scenario, "!!document.querySelector('audio') || !!navigator.serviceWorker?.controller"));
            var future = new AtomicReference<com.google.common.util.concurrent.ListenableFuture<MediaController>>();
            InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> future.set(new MediaController.Builder(context, new SessionToken(context, new ComponentName(context, PlaybackService.class))).buildAsync()));
            MediaController controller = future.get().get(10, TimeUnit.SECONDS);
            try {
                Thread.sleep(700);
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> {
                    assertTrue(controller.isPlaying());
                    assertEquals("member-track", controller.getCurrentMediaItem().mediaId);
                    assertEquals(2, controller.getMediaItemCount()); assertEquals(1, controller.getCurrentMediaItemIndex());
                    assertEquals("member private song", controller.getMediaMetadata().title.toString());
                    assertTrue(controller.getDuration() > 599000);
                    controller.seekTo(12000);
                });
                Thread.sleep(500);
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertTrue(controller.getCurrentPosition() >= 12000); controller.pause(); });
                waitFor(web, scenario, "!!document.querySelector('[data-omni-player] button[aria-label=Play]')");
                android.app.NotificationManager notifications = (android.app.NotificationManager) context.getSystemService(Context.NOTIFICATION_SERVICE);
                android.media.session.MediaSession.Token token = null;
                for (android.service.notification.StatusBarNotification entry : notifications.getActiveNotifications()) {
                    if (entry.getNotification().extras.getParcelable(android.app.Notification.EXTRA_MEDIA_SESSION) instanceof android.media.session.MediaSession.Token) {
                        token = entry.getNotification().extras.getParcelable(android.app.Notification.EXTRA_MEDIA_SESSION);
                    }
                }
                assertNotNull("Native media notification missing", token);
                android.media.session.MediaController systemController = new android.media.session.MediaController(context, token);
                assertEquals("member private song", systemController.getMetadata().getString(android.media.MediaMetadata.METADATA_KEY_TITLE));
                long artworkDeadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10);
                android.graphics.Bitmap nativeCover = null;
                while (System.nanoTime() < artworkDeadline) {
                    nativeCover = systemController.getMetadata().getBitmap(android.media.MediaMetadata.METADATA_KEY_ALBUM_ART);
                    if (nativeCover != null) break;
                    Thread.sleep(100);
                }
                assertNotNull("Authenticated platform session artwork missing", nativeCover);
                ArtworkTest.assertColor(0xffc53030, nativeCover.getPixel(nativeCover.getWidth() / 2, nativeCover.getHeight() / 2));
                boolean notificationCover = false;
                for (android.service.notification.StatusBarNotification entry : notifications.getActiveNotifications()) {
                    android.graphics.drawable.Icon icon = entry.getNotification().getLargeIcon();
                    if (icon != null) {
                        android.graphics.drawable.Drawable drawable = icon.loadDrawable(context);
                        if (drawable instanceof android.graphics.drawable.BitmapDrawable) {
                            android.graphics.Bitmap bitmap = ((android.graphics.drawable.BitmapDrawable) drawable).getBitmap();
                            ArtworkTest.assertColor(0xffc53030, bitmap.getPixel(bitmap.getWidth() / 2, bitmap.getHeight() / 2));
                            notificationCover = true;
                        }
                    }
                }
                assertTrue("Native media notification artwork missing", notificationCover);
                waitFor(web, scenario, "document.querySelector('[data-omni-player]')?.innerHTML.includes('/__engine/')");
                systemController.getTransportControls().play();
                awaitPlaying(controller);
                try (ProgramArtwork independentArtwork = new ProgramArtwork(connection)) {
                    artworkMode(connection, origin, "invalid");
                    try {
                        independentArtwork.loadBitmap(ProgramArtwork.Companion.uri(connection.getGeneration(), "member-track")).get(10, TimeUnit.SECONDS);
                        fail("Invalid image should not decode");
                    } catch (java.util.concurrent.ExecutionException expected) { assertNotNull(expected.getCause()); }
                    InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> {
                        assertTrue("Artwork failure must not interrupt audio", controller.isPlaying());
                        assertNull(controller.getPlayerError());
                        assertEquals(1, controller.getCurrentMediaItemIndex());
                    });
                    assertNotNull(connection.cookieHeader(connection.getGeneration()));
                } finally { artworkMode(connection, origin, ""); }
                Thread.sleep(300);
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> assertTrue(controller.isPlaying()));
                // A competing Android media focus request must pause the native program.
                android.media.AudioManager audio = (android.media.AudioManager) context.getSystemService(Context.AUDIO_SERVICE);
                android.media.AudioManager.OnAudioFocusChangeListener focus = change -> {};
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> assertEquals(android.media.AudioManager.AUDIOFOCUS_REQUEST_GRANTED,
                    audio.requestAudioFocus(focus, android.media.AudioManager.STREAM_MUSIC, android.media.AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)));
                Thread.sleep(500);
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertFalse(controller.isPlaying()); audio.abandonAudioFocus(focus); controller.play(); });
                Thread.sleep(300);
                // Bridge modes belong to the service, not the Activity. Queue indices remain original.
                // Shuffle and repeat from the full player; one Repeat press repeats the whole queue.
                ui.openPlayer(); ui.tapInPlayer("Shuffle"); ui.waitFor("window.__pb?.shuffle===true"); ui.tapInPlayer("Repeat");
                waitFor(web, scenario, "window.__pb?.repeat===2 && window.__pb.shuffle===true");
                ui.closePlayer();
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.state().then(s=>window.__modes=s)");
                waitFor(web, scenario, "window.__modes?.shuffle===true && window.__modes?.repeat===2 && window.__modes?.queue.length===2 && window.__modes?.index===1 && window.__modes?.hasNext===true");
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'repeat',mode:9}).then(()=>window.__invalid=false,()=>window.__invalid=true)");
                waitFor(web, scenario, "window.__invalid===true");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertTrue(controller.getShuffleModeEnabled()); assertEquals(Player.REPEAT_MODE_ALL, controller.getRepeatMode()); });
                scenario.moveToState(androidx.lifecycle.Lifecycle.State.CREATED);
                Thread.sleep(900);
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertTrue(controller.isPlaying()); assertTrue(controller.getCurrentPosition() > 12500); });
                scenario.moveToState(androidx.lifecycle.Lifecycle.State.RESUMED);
                scenario.recreate();
                waitFor(web, scenario, "!!document.querySelector('[data-omni-player] button[aria-label=Pause]')");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> assertTrue(controller.getCurrentPosition() > 12500));
                // Do not capture the loader just because the hidden Solid subtree already exists.
                waitFor(web, scenario, "!document.documentElement.hasAttribute('data-booting') && !document.getElementById('startup-screen') && !!document.querySelector('[data-omni-player] button[aria-label^=\"NORMAL:\"]')");
                try (android.os.ParcelFileDescriptor command = InstrumentationRegistry.getInstrumentation().getUiAutomation().executeShellCommand("screencap -p /sdcard/Download/soundsible-s2-program.png");
                     java.io.InputStream output = new android.os.ParcelFileDescriptor.AutoCloseInputStream(command)) { while (output.read() != -1) {} }
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.state().then(s=>window.__restored=s)");
                waitFor(web, scenario, "window.__restored?.shuffle===true && window.__restored?.repeat===2 && window.__restored?.index===1");
                // Restore sequential end semantics via the same asynchronous bridge.
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'shuffle',enabled:false}).then(()=>window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'repeat',mode:0})).then(s=>window.__sequential=s)");
                waitFor(web, scenario, "window.__sequential?.shuffle===false && window.__sequential?.repeat===0 && window.__sequential?.hasNext===false");
                // Ending is observed from native state, not a JS clock.
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> controller.seekTo(599700));
                Thread.sleep(1200);
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertEquals(Player.STATE_ENDED, controller.getPlaybackState()); assertFalse(controller.isPlaying()); });
                try (okhttp3.Response response = connection.execute("/api/android-fixture/audio-stats", "GET", null, java.util.Collections.emptyMap(), connection.getGeneration(), "audio-stats", 8000)) {
                    String stats = response.body().string(); assertTrue("Native streaming did not request a real byte range: " + stats, stats.contains("206"));
                }
                // Two occurrences of one file remain two queue entries, including OS next/previous.
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'queue',tracks:[{source:'local',id:'member-track',title:'first occurrence',artist:'member'},{source:'local',id:'member-track',title:'second occurrence',artist:'member'}],index:0}).then(()=>window.__queueAccepted=true)");
                waitFor(web, scenario, "window.__queueAccepted===true && !!document.querySelector('[data-omni-player] button[aria-label=Pause]')");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertEquals(2, controller.getMediaItemCount()); controller.seekToNextMediaItem(); });
                Thread.sleep(500);
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertEquals(1, controller.getCurrentMediaItemIndex()); assertEquals("second occurrence", controller.getMediaMetadata().title.toString()); controller.seekToPreviousMediaItem(); });
                Thread.sleep(300);
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> assertEquals(0, controller.getCurrentMediaItemIndex()));
                // S2d: service-owned edits target occurrences, not duplicate track ids.
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'queue',tracks:[{source:'local',id:'member-track',title:'first occurrence',artist:'member'},{source:'local',id:'member-track',title:'second occurrence',artist:'member'},{source:'local',id:'member-track',title:'third occurrence',artist:'member'}],index:1}).then(()=>window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'shuffle',enabled:true})).then(()=>window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'repeat',mode:2})).then(s=>window.__beforeEdit=s)");
                waitFor(web, scenario, "window.__beforeEdit?.items.length===3 && new Set(window.__beforeEdit.items.map(i=>i.key)).size===3 && window.__pb?.items.length===3");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { controller.pause(); controller.seekTo(15000); });
                // The old programme panel edited the queue with these service commands.
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.state().then(s=>window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'move',queueToken:s.queueToken,index:2,toIndex:1,key:s.items[2].key}))");
                waitFor(web, scenario, "window.__pb?.items.map(i=>i.title).join('|')==='first occurrence|third occurrence|second occurrence'");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertEquals(2, controller.getCurrentMediaItemIndex()); assertEquals("second occurrence", controller.getMediaMetadata().title.toString()); assertTrue(controller.getCurrentPosition() >= 15000 && controller.getCurrentPosition() < 17000); assertFalse(controller.isPlaying()); assertTrue(controller.getShuffleModeEnabled()); assertEquals(Player.REPEAT_MODE_ALL, controller.getRepeatMode()); });
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'remove',queueToken:window.__beforeEdit.queueToken,key:window.__beforeEdit.items[0].key,index:0}).then(()=>window.__staleRejected=false,()=>window.__staleRejected=true)");
                waitFor(web, scenario, "window.__staleRejected===true");
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.state().then(s=>window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'remove',queueToken:s.queueToken,key:s.items[1].key,index:0})).then(()=>window.__wrongKeyRejected=false,()=>window.__wrongKeyRejected=true)");
                waitFor(web, scenario, "window.__wrongKeyRejected===true");
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.state().then(s=>window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + (connection.getGeneration() - 1) + ",action:'remove',queueToken:s.queueToken,key:s.items[0].key,index:0})).then(()=>window.__oldAccountRejected=false,()=>window.__oldAccountRejected=true)");
                waitFor(web, scenario, "window.__oldAccountRejected===true");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> assertEquals(3, controller.getMediaItemCount()));
                ui.openPlayer(); ui.tapInPlayer("Queue");
                try (android.os.ParcelFileDescriptor capture = InstrumentationRegistry.getInstrumentation().getUiAutomation().executeShellCommand("screencap -p /sdcard/Download/soundsible-s2-program.png");
                     java.io.InputStream output = new android.os.ParcelFileDescriptor.AutoCloseInputStream(capture)) { while (output.read() != -1) {} }
                ui.closePlayer();
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.state().then(s=>window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'select',queueToken:s.queueToken,index:1,key:s.items[1].key}))");
                waitFor(web, scenario, "window.__pb?.title==='third occurrence' && " + "!!document.querySelector('[data-omni-player] button[aria-label=Pause]')");
                awaitPlaying(controller);
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertEquals(1, controller.getCurrentMediaItemIndex()); assertEquals("third occurrence", controller.getMediaMetadata().title.toString()); assertTrue(controller.getCurrentPosition() < 5000); controller.pause(); controller.seekTo(17000); });
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.state().then(s=>window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'remove',queueToken:s.queueToken,index:0,key:s.items[0].key}))");
                waitFor(web, scenario, "window.__pb?.items.length===2");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertEquals(0, controller.getCurrentMediaItemIndex()); assertEquals("third occurrence", controller.getMediaMetadata().title.toString()); assertTrue(controller.getCurrentPosition() >= 17000 && controller.getCurrentPosition() < 19000); assertFalse(controller.isPlaying()); });
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.state().then(s=>window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'remove',queueToken:s.queueToken,index:0,key:s.items[0].key}))");
                waitFor(web, scenario, "window.__pb?.items.length===1");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertEquals("second occurrence", controller.getMediaMetadata().title.toString()); assertFalse(controller.isPlaying()); assertTrue(controller.getCurrentPosition() < 5000); });
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.state().then(s=>window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'remove',queueToken:s.queueToken,index:0,key:s.items[0].key}))");
                waitFor(web, scenario, "window.__pb?.items.length===0");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertEquals(0, controller.getMediaItemCount()); assertFalse(controller.isPlaying()); assertTrue(controller.getShuffleModeEnabled()); assertEquals(Player.REPEAT_MODE_ALL, controller.getRepeatMode()); });
                // S2e: add from the real library menu without replacing the service's program.
                ui.go("/songs"); ui.rowMenu("member private song"); ui.choose("Add to queue");
                waitFor(web, scenario, "window.__pb?.items.length===1 && !!document.querySelector('[data-omni-player] button[aria-label=Play]')");
                web.evaluate(scenario, "window.__insertReady=false;window.__insertReadyTimer=setInterval(()=>window.Capacitor.Plugins.SoundsiblePlayback.state().then(s=>{if(s.state===3 && s.durationMs>=600000){window.__insertReady=true;clearInterval(window.__insertReadyTimer)}}),100)");
                waitFor(web, scenario, "window.__insertReady===true");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertEquals(1, controller.getMediaItemCount()); assertFalse(controller.getPlayWhenReady()); assertTrue(controller.getShuffleModeEnabled()); assertEquals(Player.REPEAT_MODE_ALL, controller.getRepeatMode()); controller.seekTo(23000); });
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.state().then(s=>window.__beforeInsert=s)");
                waitFor(web, scenario, "window.__beforeInsert?.items.length===1");
                ui.go("/songs"); ui.rowMenu("member private song");
                waitFor(web, scenario, "!!__ui.item('Play next') && !!__ui.item('Add to queue')");
                web.evaluate(scenario, "window.__menuPainted=false;requestAnimationFrame(()=>requestAnimationFrame(()=>window.__menuPainted=true))");
                waitFor(web, scenario, "window.__menuPainted===true && [__ui.item('Play next'),__ui.item('Add to queue')].every(b=>{const r=b.getBoundingClientRect();return r.top>=0 && r.bottom<=innerHeight && r.left>=0 && r.right<=innerWidth})");
                try (android.os.ParcelFileDescriptor capture = InstrumentationRegistry.getInstrumentation().getUiAutomation().executeShellCommand("screencap -p /sdcard/Download/soundsible-s2e-menu.png");
                     java.io.InputStream output = new android.os.ParcelFileDescriptor.AutoCloseInputStream(capture)) { while (output.read() != -1) {} }
                ui.choose("Play next");
                waitFor(web, scenario, "window.__pb?.items.length===2");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertEquals(0, controller.getCurrentMediaItemIndex()); assertFalse(controller.getPlayWhenReady()); assertTrue("Insertion retained seek: " + controller.getCurrentPosition(), controller.getCurrentPosition() >= 23000 && controller.getCurrentPosition() < 24000); });
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.state().then(s=>window.__inserted=s)");
                waitFor(web, scenario, "window.__inserted?.items.length===2 && window.__inserted.items[0].key===window.__beforeInsert.items[0].key && window.__inserted.items[0].id===window.__inserted.items[1].id && window.__inserted.items[0].key!==window.__inserted.items[1].key");
                // The same order token cannot authorize 'after current' once OS navigation changed the anchor.
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> controller.seekTo(1, 27000));
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'insertAfter',queueToken:window.__inserted.queueToken,index:0,key:window.__inserted.items[0].key,tracks:[{source:'local',id:'member-track'}]}).then(()=>window.__anchorRejected=false,()=>window.__anchorRejected=true)");
                waitFor(web, scenario, "window.__anchorRejected===true");
                // Invalid batches are atomic; enforce the remaining capacity on the service queue.
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'append',queueToken:window.__inserted.queueToken,tracks:[{source:'local',id:'member-track'},{source:'local',id:''}]}).then(()=>window.__batchRejected=false,()=>window.__batchRejected=true)");
                waitFor(web, scenario, "window.__batchRejected===true");
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'append',queueToken:window.__inserted.queueToken,tracks:Array.from({length:999},()=>({source:'local',id:'member-track'}))}).then(()=>window.__limitRejected=false,()=>window.__limitRejected=true)");
                waitFor(web, scenario, "window.__limitRejected===true");
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'append',queueToken:window.__beforeInsert.queueToken,tracks:[{source:'local',id:'member-track'}]}).then(()=>window.__insertOrderRejected=false,()=>window.__insertOrderRejected=true)");
                waitFor(web, scenario, "window.__insertOrderRejected===true");
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + (connection.getGeneration()-1) + ",action:'append',queueToken:window.__inserted.queueToken,tracks:[{source:'local',id:'member-track'}]}).then(()=>window.__insertAccountRejected=false,()=>window.__insertAccountRejected=true)");
                waitFor(web, scenario, "window.__insertAccountRejected===true");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertEquals(2, controller.getMediaItemCount()); assertEquals(1, controller.getCurrentMediaItemIndex()); assertTrue(controller.getCurrentPosition() >= 27000 && controller.getCurrentPosition() < 28000); controller.play(); });
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.state().then(s=>window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'append',queueToken:s.queueToken,tracks:[{source:'local',id:'member-track',title:'appended',artist:'member'}]}))");
                waitFor(web, scenario, "window.__pb?.items.length===3 && !!document.querySelector('[data-omni-player] button[aria-label=Pause]')");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertEquals(1, controller.getCurrentMediaItemIndex()); assertEquals("appended", controller.getMediaItemAt(2).mediaMetadata.title.toString()); assertTrue(controller.getCurrentPosition() >= 27000); assertTrue(controller.getPlayWhenReady()); controller.pause(); });
                scenario.recreate();
                waitFor(web, scenario, "window.__pb?.items.length===3 && !!document.querySelector('[data-omni-player] button[aria-label=Play]')");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertEquals(1, controller.getCurrentMediaItemIndex()); assertTrue(controller.getShuffleModeEnabled()); assertEquals(Player.REPEAT_MODE_ALL, controller.getRepeatMode()); });
                // Insert in the middle of the visible order, preserving its existing successor/key.
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.state().then(s=>{window.__middleBefore=s;return window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'insertAfter',queueToken:s.queueToken,index:s.index,key:s.items[s.index].key,tracks:[{source:'local',id:'member-track',title:'inserted middle'}]})})");
                waitFor(web, scenario, "window.Capacitor && window.__pb?.items.length===4");
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.state().then(s=>window.__middleAfter=s)");
                waitFor(web, scenario, "window.__middleAfter?.items.length===4 && window.__middleAfter.items[2].title==='inserted middle' && window.__middleAfter.items[3].key===window.__middleBefore.items[2].key && new Set(window.__middleAfter.items.map(i=>i.key)).size===4");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertEquals(1, controller.getCurrentMediaItemIndex()); assertFalse(controller.getPlayWhenReady()); });
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.state().then(s=>window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'stop',queueToken:s.queueToken})).then(()=>window.Capacitor.Plugins.SoundsiblePlayback.state()).then(s=>window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'insertAfter',index:-1,key:'',queueToken:s.queueToken,tracks:[{source:'local',id:'member-track',title:'empty after'}]}))");
                waitFor(web, scenario, "window.__pb?.items.length===1 && window.__pb?.title==='empty after'");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertEquals(0, controller.getCurrentMediaItemIndex()); assertFalse(controller.getPlayWhenReady()); assertTrue(controller.getCurrentPosition() < 1000); });
                // S2f: actual truncated HTTP body -> retained paused program -> Activity recreation while API unavailable.
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'queue',tracks:[{source:'local',id:'member-track',title:'recover first'},{source:'local',id:'member-track',title:'recover current'},{source:'local',id:'member-track',title:'recover last'}],index:1}).then(()=>window.__recoveryStarted=true)");
                waitFor(web, scenario, "window.__recoveryStarted===true && !!document.querySelector('[data-omni-player] button[aria-label=Pause]')");
                awaitPlaying(controller);
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { controller.setShuffleModeEnabled(true); controller.setRepeatMode(Player.REPEAT_MODE_ALL); controller.pause(); });
                waitFor(web, scenario, "window.__pb?.repeat===2 && window.__pb.shuffle===true");
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.state().then(s=>window.__recoveryBefore=s)");
                waitFor(web, scenario, "window.__recoveryBefore?.items.length===3");
                final AtomicReference<String> recoveryToken = new AtomicReference<>();
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> recoveryToken.set(ProgramQueue.INSTANCE.token(controller)));
                connectionFailure(connection, origin, "stream-cut", true);
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> controller.seekTo(540000));
                waitFor(web, scenario, "!!document.querySelector('[data-omni-player] button[aria-label=Retry]') && !!window.__pb?.errorKind");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertFalse(controller.getPlayWhenReady()); assertEquals(1, controller.getCurrentMediaItemIndex()); assertEquals(540000, controller.getCurrentPosition()); assertEquals(recoveryToken.get(), ProgramQueue.INSTANCE.token(controller)); });
                int failedRequests = streamRequests(connection, origin);
                Thread.sleep(1200);
                assertEquals("No background retry while failed", failedRequests, streamRequests(connection, origin));
                connectionFailure(connection, origin, "connection-failure", true);
                scenario.recreate();
                // The station cannot confirm the account, so the app waits on its connection screen; the programme stays with the service.
                waitFor(web, scenario, "document.body.innerText.includes(\"Couldn't reach your station\") && !document.querySelector('#login-password')");
                web.evaluate(scenario, "window.__recoveryPainted=false;requestAnimationFrame(()=>requestAnimationFrame(()=>window.__recoveryPainted=true))");
                waitFor(web, scenario, "window.__recoveryPainted===true");
                try (android.os.ParcelFileDescriptor capture = InstrumentationRegistry.getInstrumentation().getUiAutomation().executeShellCommand("screencap -p /sdcard/Download/soundsible-s2f-recovery.png");
                     java.io.InputStream output = new android.os.ParcelFileDescriptor.AutoCloseInputStream(capture)) { while (output.read() != -1) {} }
                apiPermissionFailure(connection, origin);
                scenario.recreate();
                waitFor(web, scenario, "document.body.innerText.includes('Your account cannot access this resource.') && !document.body.innerText.includes(\"Couldn't reach your station\") && !document.querySelector('#login-password')");
                connectionFailure(connection, origin, "stream-cut", false);
                connectionFailure(connection, origin, "connection-failure", false);
                // Reopening the app reopens the player on the retained programme, whose own Retry resumes it.
                scenario.recreate(); ui.awaitPlayer();
                web.evaluate(scenario, "document.querySelector('[data-omni-player] button[aria-label=Retry]').click()");
                waitFor(web, scenario, "!document.querySelector('[data-omni-player] button[aria-label=Retry]') && window.__pb?.positionMs===540000");
                web.evaluate(scenario, "window.__recovered=false;window.__recoveredTimer=setInterval(()=>window.Capacitor.Plugins.SoundsiblePlayback.state().then(s=>{if(s.state===3){window.__recovered=true;clearInterval(window.__recoveredTimer)}}),100)");
                waitFor(web, scenario, "window.__recovered===true");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertFalse(controller.getPlayWhenReady()); assertEquals(540000, controller.getCurrentPosition()); assertEquals(recoveryToken.get(), ProgramQueue.INSTANCE.token(controller)); assertTrue(controller.getShuffleModeEnabled()); assertEquals(Player.REPEAT_MODE_ALL, controller.getRepeatMode()); });
                ui.awaitPlayer();

                // Recovery with a retained Play intention resumes only on explicit retry.
                connectionFailure(connection, origin, "stream-cut", true);
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { controller.play(); controller.seekTo(420000); });
                // A failed song's transport button is its retry; the play intention stays with the service.
                waitFor(web, scenario, "!!document.querySelector('[data-omni-player] button[aria-label=Retry]')");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertTrue(controller.getPlayWhenReady()); assertFalse(controller.isPlaying()); assertEquals(recoveryToken.get(), ProgramQueue.INSTANCE.token(controller)); });
                connectionFailure(connection, origin, "stream-cut", false);
                web.evaluate(scenario, "document.querySelector('[data-omni-player] button[aria-label=Retry]').click();window.__playingRecovered=false;window.__playingTimer=setInterval(()=>window.Capacitor.Plugins.SoundsiblePlayback.state().then(s=>{if(s.playing){window.__playingRecovered=true;clearInterval(window.__playingTimer)}}),100)");
                waitFor(web, scenario, "window.__playingRecovered===true");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertEquals(1, controller.getCurrentMediaItemIndex()); assertEquals(recoveryToken.get(), ProgramQueue.INSTANCE.token(controller)); assertTrue(controller.getCurrentPosition() >= 420000 && controller.getCurrentPosition() < 425000); controller.pause(); });
                // A new source failure is visible, and explicit play retries the same position/queue.
                audioFailure(connection, origin, 503);
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'queue',tracks:[{source:'local',id:'member-track',title:'retry',artist:'member'}],index:0})");
                waitFor(web, scenario, "!!window.__pb?.errorKind");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertFalse(controller.isPlaying()); assertEquals(1, controller.getMediaItemCount()); });
                audioFailure(connection, origin, 0);
                web.evaluate(scenario, "document.querySelector('[data-omni-player] button[aria-label=Retry]').click()");
                waitFor(web, scenario, "!!document.querySelector('[data-omni-player] button[aria-label=Pause]')");
                audioFailure(connection, origin, 403);
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'queue',tracks:[{source:'local',id:'member-track',title:'denied',artist:'member'}],index:0})");
                // The service refuses the song; the shared player reports it as unavailable.
                waitFor(web, scenario, "window.__pb?.errorStatus===403 && !!document.querySelector('[data-omni-player] button[aria-label=Retry]')");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> assertFalse(controller.isPlaying()));
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.state().then(s=>window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'retry',queueToken:s.queueToken,index:s.index,key:s.items[s.index].key})).then(()=>window.__permissionRetryRejected=false,()=>window.__permissionRetryRejected=true)");
                waitFor(web, scenario, "window.__permissionRetryRejected===true");
                audioFailure(connection, origin, 0);
                // Revoke the real session while a new audio source is in flight. 401 must leave login, not a playing queue.
                try (okhttp3.Response response = connection.getClient().newCall(new okhttp3.Request.Builder().url(origin + "/__fixture/revoke")
                    .header("X-Android-Fixture", "isolated").post(okhttp3.RequestBody.create("{\"account\":\"member\"}", okhttp3.MediaType.get("application/json"))).build()).execute()) { assertEquals(200, response.code()); }
                connectionFailure(connection, origin, "connection-failure", true);
                scenario.recreate();
                waitFor(web, scenario, "document.body.innerText.includes(\"Couldn't reach your station\") && !document.querySelector('#login-password')");
                connectionFailure(connection, origin, "connection-failure", false);
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'queue',tracks:[{source:'local',id:'member-track',title:'revoked',artist:'member'}],index:0})");
                waitFor(web, scenario, "!!document.querySelector('#login-password') && window.__pb?.items.length===0");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertFalse(controller.isPlaying()); assertEquals(0, controller.getMediaItemCount()); });
                ui.login("member", "android-test"); ui.go("/songs"); ui.playRow("member private song");
                waitFor(web, scenario, "!!document.querySelector('[data-omni-player] button[aria-label=Pause]')");
                web.evaluate(scenario, "window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'shuffle',enabled:true}).then(()=>window.Capacitor.Plugins.SoundsiblePlayback.command({generation:" + connection.getGeneration() + ",action:'repeat',mode:1})).then(()=>window.__logoutModes=true)");
                waitFor(web, scenario, "window.__logoutModes===true");
                // Account change clears queue before another identity can start a program.
                ui.signOut();
                waitFor(web, scenario, "!!document.querySelector('#login-password') && window.__pb?.items.length===0");
                InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> { assertEquals(0, controller.getMediaItemCount()); assertFalse(controller.getShuffleModeEnabled()); assertEquals(Player.REPEAT_MODE_OFF, controller.getRepeatMode()); });
            } finally { InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> controller.release()); }
        } finally { connection.clearSession(true); }
    }
}
