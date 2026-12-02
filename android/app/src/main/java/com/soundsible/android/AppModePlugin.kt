package com.soundsible.android

import android.os.Handler
import android.os.Looper
import com.getcapacitor.JSObject
import com.getcapacitor.Plugin
import com.getcapacitor.PluginCall
import com.getcapacitor.PluginMethod
import com.getcapacitor.annotation.CapacitorPlugin

/** The UI can request a mode, but the native runtime owns the change. */
@CapacitorPlugin(name = "SoundsibleAppMode")
class AppModePlugin : Plugin() {
    private val main = Handler(Looper.getMainLooper())
    private val connection get() = EngineConnection.shared(context)

    private fun snapshot(activity: Boolean = false) = JSObject().put("mode", connection.mode.name.lowercase())
        .put("generation", connection.generation)
        .put("stationConfigured", connection.origin.isNotEmpty())
        .put("downloading", activity && connection.station && connection.origin.isNotEmpty() &&
            runCatching { !connection.offline.idle() }.getOrDefault(false))

    @PluginMethod fun state(call: PluginCall) {
        main.post { call.resolve(snapshot(call.getBoolean("activity", false) == true)) }
    }

    @PluginMethod fun select(call: PluginCall) {
        main.post {
            try {
                val mode = when (call.getString("mode")) {
                    "station" -> AppMode.STATION
                    "device" -> AppMode.DEVICE
                    else -> error("INVALID_MODE")
                }
                connection.selectMode(mode)
                // The reset listeners enqueue their cleanup on the player looper.
                main.post { call.resolve(snapshot()) }
            } catch (_: Exception) {
                call.reject("Could not switch libraries.", "APP_MODE")
            }
        }
    }
}

internal enum class AppMode { STATION, DEVICE }
