package com.soundsible.android

import android.app.Activity
import android.content.Intent
import android.net.Uri
import androidx.activity.result.ActivityResult
import com.getcapacitor.JSObject
import com.getcapacitor.Plugin
import com.getcapacitor.PluginCall
import com.getcapacitor.PluginMethod
import com.getcapacitor.annotation.ActivityCallback
import com.getcapacitor.annotation.CapacitorPlugin
import java.util.concurrent.Executors

@CapacitorPlugin(name = "SoundsibleLibrary")
class StandaloneLibraryPlugin : Plugin() {
    private val executor = Executors.newSingleThreadExecutor()
    private lateinit var library: StandaloneLibrary

    override fun load() {
        library = StandaloneLibrary.shared(context)
    }

    private fun perform(call: PluginCall, operation: () -> JSObject) {
        executor.execute {
            try {
                call.resolve(operation())
            } catch (error: Exception) {
                android.util.Log.w("SoundsibleLibrary", "Library operation failed", error)
                call.reject("Library operation failed", "STANDALONE_LIBRARY")
            }
        }
    }

    @PluginMethod fun snapshot(call: PluginCall) = perform(call) {
        JSObject.fromJSONObject(library.snapshot())
    }

    @PluginMethod fun favourite(call: PluginCall) = perform(call) {
        library.setFavourite(requireNotNull(call.getString("id")), requireNotNull(call.getBoolean("favourite")))
        JSObject.fromJSONObject(library.snapshot())
    }

    @PluginMethod fun remove(call: PluginCall) = perform(call) {
        library.remove(requireNotNull(call.getString("id")))
        JSObject.fromJSONObject(library.snapshot())
    }

    @PluginMethod fun playlist(call: PluginCall) = perform(call) {
        library.savePlaylist(call.getString("previous"), call.getString("name"), call.getArray("tracks"))
        JSObject.fromJSONObject(library.snapshot())
    }

    @PluginMethod fun chooseAudio(call: PluginCall) {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "audio/*"
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        }
        startActivityForResult(call, intent, "audioChosen")
    }

    @ActivityCallback
    private fun audioChosen(call: PluginCall?, result: ActivityResult) {
        if (call == null) return
        val data = result.data
        if (result.resultCode != Activity.RESULT_OK || data == null) {
            call.resolve(JSObject().put("cancelled", true))
            return
        }
        val selected = linkedSetOf<Uri>()
        data.data?.let(selected::add)
        data.clipData?.let { clip -> repeat(clip.itemCount) { selected.add(clip.getItemAt(it).uri) } }
        perform(call) {
            var imported = 0
            var skipped = 0
            var failed = 0
            for (uri in selected) {
                try {
                    if (library.import(uri)) imported++ else skipped++
                } catch (_: Exception) {
                    failed++
                }
            }
            JSObject.fromJSONObject(library.snapshot())
                .put("imported", imported).put("skipped", skipped).put("failed", failed)
        }
    }

    override fun handleOnDestroy() {
        executor.shutdown()
    }
}
