package com.soundsible.android;

import static org.junit.Assert.*;
import android.content.Context;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import java.io.File;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;

/** Covers cached on disk belong to one account: switching account or logging out removes them. */
@RunWith(AndroidJUnit4.class)
public class StationArtCacheTest {
    private static File cachedCover(Context context, String name) throws Exception {
        File dir = new File(context.getFilesDir(), StationArtwork.DISK_DIR);
        assertTrue(dir.isDirectory() || dir.mkdirs());
        File cover = new File(dir, name + ".art");
        assertTrue(cover.createNewFile() || cover.exists());
        return cover;
    }

    @Test public void accountSwitchAndLogoutRemoveCachedCovers() throws Exception {
        Context context = InstrumentationRegistry.getInstrumentation().getTargetContext();
        EngineConnection connection = EngineConnection.shared(context);
        connection.clearSession(true);
        OfflineStore store = connection.getOffline();
        try {
            store.bind(new JSONObject().put("id", "first-account"));
            File first = cachedCover(context, "first-account-cover");
            store.bind(new JSONObject().put("id", "first-account"));
            assertTrue("signing in again as the same account keeps its covers", first.exists());

            store.bind(new JSONObject().put("id", "second-account"));
            assertFalse("another account never finds the previous account's covers", first.exists());

            File second = cachedCover(context, "second-account-cover");
            connection.clearSession(false);
            assertFalse("logout removes the account's covers", second.exists());
        } finally {
            connection.clearSession(true);
        }
    }
}
