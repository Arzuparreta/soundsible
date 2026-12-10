package com.soundsible.android

import android.net.Uri
import androidx.media3.common.util.UnstableApi
import com.soundsible.android.contract.Page
import com.soundsible.android.contract.SessionResponse
import com.soundsible.android.contract.SyncDocument
import org.json.JSONObject

/** The browse worker owns these values. A station change discards them as a unit. */
@UnstableApi
internal class CarStationContract(private val connection: EngineConnection) {
    data class Answer(val code: Int, val json: JSONObject? = null, val compatibility: String? = null)

    private var epoch = -1L
    private var account: String? = null
    private var accepted: Boolean? = null
    private var document: SyncDocument? = null
    private var collection: CarCollection? = null

    fun browse(
        parent: String,
        page: Int,
        size: Int,
        generation: Long,
        accountIdentity: String,
        requestID: String,
    ): Answer? {
        if (generation != epoch || accountIdentity != account) {
            epoch = generation
            account = accountIdentity
            accepted = null
            document = null
            collection = null
        }
        if (accepted == null) {
            val answer = read("/api/session", requestID)
            accepted = when (answer.code) {
                404 -> false
                200 -> {
                    val contract = SessionResponse.decode(checkNotNull(answer.json)).contract
                    when {
                        contract.verdict == "ok" && 1L in contract.served -> true
                        contract.verdict == "update_engine" && 0L in contract.served -> false
                        else -> return Answer(400, compatibility = contract.verdict)
                    }
                }
                else -> return answer
            }
        }
        if (accepted == false) return null

        val cursor = document?.cursor?.let { "?cursor=" + Uri.encode(it) }.orEmpty()
        val synced = read("/api/v1/sync$cursor", requestID, 64L * 1024 * 1024)
        when (synced.code) {
            200 -> {
                document = SyncDocument.decode(checkNotNull(synced.json))
                collection = CarCollection(checkNotNull(document))
            }
            304 -> Unit
            else -> return synced
        }
        val library = checkNotNull(collection)
        val rows = when {
            parent == ProgramCarLibrary.ROOT || parent == "recently-added" -> {
                val answer = read("/api/v1/pages/home", requestID)
                if (answer.code != 200) return answer
                val home = Page.decode(checkNotNull(answer.json))
                if (parent == ProgramCarLibrary.ROOT) library.root(home) else library.recentlyAdded(home)
            }
            parent == "recently-played" -> {
                val answer = read("/api/playback/state", requestID)
                if (answer.code !in listOf(200, 204)) return answer
                library.resume(answer.json?.optString("track_id").orEmpty(), answer.json?.optJSONObject("track"))
            }
            parent.startsWith(ProgramCarLibrary.SEARCH) -> library.search(parent.removePrefix(ProgramCarLibrary.SEARCH))
            else -> library.children(parent) ?: return Answer(404)
        }
        // The root's offline folder is added by the caller before paging.
        if (parent == ProgramCarLibrary.ROOT) return Answer(200, JSONObject().put("items", org.json.JSONArray(rows)))
        return Answer(200, CarCollection.page(rows, page, size))
    }

    private fun read(path: String, requestID: String, maxBytes: Long = 262144): Answer {
        val headers = mapOf("X-Soundsible-Contract" to "1")
        return connection.execute(path, "GET", null, headers, epoch, requestID, 10000).use { response ->
            if (response.code != 200) return@use Answer(response.code)
            val read = response.peekBody(maxBytes + 1).bytes()
            require(read.size.toLong() <= maxBytes)
            Answer(response.code, JSONObject(read.toString(Charsets.UTF_8)))
        }
    }
}
