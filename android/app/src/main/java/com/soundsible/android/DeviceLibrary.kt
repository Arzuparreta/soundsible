package com.soundsible.android

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.AtomicFile
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.provider.OpenableColumns
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.security.DigestInputStream
import java.security.MessageDigest
import java.time.Instant

/** The single-device catalog owns its bytes. A picker grant is needed only during import. */
internal class DeviceLibrary(context: Context) : AutoCloseable {
    companion object {
        private var instance: DeviceLibrary? = null

        @Synchronized fun shared(context: Context): DeviceLibrary =
            instance ?: DeviceLibrary(context).also { instance = it }
    }

    private val appContext = context.applicationContext
    private val audio = File(appContext.filesDir, "device-audio")
    private val artwork = File(appContext.filesDir, "device-artwork")
    private val validId = Regex("[a-f0-9]{64}")
    private val database = object : SQLiteOpenHelper(appContext, "device-library.db", null, 2) {
        override fun onCreate(db: SQLiteDatabase) {
            db.execSQL("CREATE TABLE tracks (id TEXT PRIMARY KEY, metadata TEXT NOT NULL, favourite INTEGER NOT NULL DEFAULT 0)")
            db.execSQL("CREATE TABLE playlists (name TEXT PRIMARY KEY, tracks TEXT NOT NULL)")
            createPlayback(db)
        }

        private fun createPlayback(db: SQLiteDatabase) {
            db.execSQL("CREATE TABLE playback (slot INTEGER PRIMARY KEY CHECK (slot = 1), program TEXT NOT NULL)")
        }

        override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
            if (oldVersion == 1 && newVersion == 2) createPlayback(db)
            else error("Unsupported library migration")
        }
    }.apply { setWriteAheadLoggingEnabled(true) }

    override fun close() = database.close()

    private fun audioFile(id: String): File? =
        if (validId.matches(id)) File(audio, id).takeIf { it.isFile } else null

    /** A file left behind by a failed unlink is never a playable library entry. */
    fun file(id: String): File? = audioFile(id)?.takeIf {
        database.readableDatabase.rawQuery("SELECT 1 FROM tracks WHERE id = ?", arrayOf(id)).use { row -> row.moveToFirst() }
    }

    fun artwork(id: String): File? =
        if (validId.matches(id)) File(artwork, "$id.jpg").takeIf { it.isFile } else null

    fun readProgram(): String? = database.readableDatabase.rawQuery("SELECT program FROM playback WHERE slot = 1", null)
        .use { if (it.moveToFirst()) it.getString(0) else null }

    fun writeProgram(program: String?) {
        val db = database.writableDatabase
        if (program == null) db.delete("playback", null, null)
        else db.replaceOrThrow("playback", null, ContentValues().apply {
            put("slot", 1)
            put("program", program)
        })
    }

    fun snapshot(): JSONObject {
        val tracks = JSONArray()
        val favourites = JSONArray()
        val playlists = JSONObject()
        database.readableDatabase.rawQuery("SELECT id, metadata, favourite FROM tracks ORDER BY rowid", null).use {
            while (it.moveToNext()) {
                val id = it.getString(0)
                if (audioFile(id) == null) continue
                tracks.put(JSONObject(it.getString(1)))
                if (it.getInt(2) != 0) favourites.put(id)
            }
        }
        database.readableDatabase.rawQuery("SELECT name, tracks FROM playlists ORDER BY rowid", null).use {
            while (it.moveToNext()) playlists.put(it.getString(0), JSONArray(it.getString(1)))
        }
        return JSONObject().put("tracks", tracks).put("favourites", favourites).put("playlists", playlists)
    }

    fun setFavourite(id: String, favourite: Boolean) {
        require(database.writableDatabase.update("tracks", ContentValues().apply {
            put("favourite", if (favourite) 1 else 0)
        }, "id = ?", arrayOf(id)) == 1)
    }

    @Synchronized fun remove(id: String) {
        require(validId.matches(id))
        val db = database.writableDatabase
        db.beginTransaction()
        try {
            require(db.delete("tracks", "id = ?", arrayOf(id)) == 1)
            val updates = mutableListOf<Pair<String, JSONArray>>()
            db.rawQuery("SELECT name, tracks FROM playlists", null).use {
                while (it.moveToNext()) {
                    val previous = JSONArray(it.getString(1))
                    val remaining = JSONArray()
                    for (index in 0 until previous.length()) {
                        val track = previous.getString(index)
                        if (track != id) remaining.put(track)
                    }
                    if (remaining.length() != previous.length()) updates.add(it.getString(0) to remaining)
                }
            }
            for ((name, tracks) in updates) {
                db.update("playlists", ContentValues().apply { put("tracks", tracks.toString()) }, "name = ?", arrayOf(name))
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
        audioFile(id)?.delete()
        artwork(id)?.delete()
    }

    fun savePlaylist(previous: String?, name: String?, ids: JSONArray?) {
        val db = database.writableDatabase
        db.beginTransaction()
        try {
            if (previous != null && previous != name) require(db.delete("playlists", "name = ?", arrayOf(previous)) == 1)
            if (name != null) {
                require(name.isNotBlank() && name.length <= 200 && name !in setOf("__proto__", "constructor", "prototype") && ids != null)
                val values = ContentValues().apply {
                    put("name", name)
                    put("tracks", ids.toString())
                }
                if (previous == name) require(db.update("playlists", values, "name = ?", arrayOf(name)) == 1)
                else db.insertOrThrow("playlists", null, values)
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    fun import(uri: Uri): Boolean {
        require(uri.scheme == "content")
        check(audio.isDirectory || audio.mkdirs())
        val resolver = appContext.contentResolver
        val filename = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null }
        val pending = File.createTempFile("import-", ".part", audio)
        try {
            val digest = MessageDigest.getInstance("SHA-256")
            resolver.openInputStream(uri)?.use { source ->
                DigestInputStream(source, digest).use { input ->
                    FileOutputStream(pending).use { target ->
                        input.copyTo(target)
                        target.fd.sync()
                    }
                }
            } ?: error("The selected document is unavailable")
            val id = digest.digest().joinToString("") { "%02x".format(it) }
            return commitImport(pending, id, filename)
        } finally {
            pending.delete()
        }
    }

    @Synchronized
    private fun commitImport(pending: File, id: String, filename: String?): Boolean {
        val db = database.writableDatabase
        val exists = db.rawQuery("SELECT 1 FROM tracks WHERE id = ?", arrayOf(id)).use { it.moveToFirst() }
        val destination = File(audio, id)
        if (exists && destination.isFile) return false
        val metadata = readMetadata(pending, id, filename)
        if (!destination.isFile) check(pending.renameTo(destination))
        if (exists) return false
        db.insertOrThrow("tracks", null, ContentValues().apply {
            put("id", id)
            put("metadata", metadata.toString())
        })
        return true
    }

    private fun readMetadata(source: File, id: String, filename: String?): JSONObject {
        val reader = MediaMetadataRetriever()
        try {
            source.inputStream().use { reader.setDataSource(it.fd) }
            fun text(key: Int) = reader.extractMetadata(key)?.trim()?.take(512)?.takeIf(String::isNotBlank)
            fun number(key: Int) = text(key)?.substringBefore('/')?.toIntOrNull()
            require(text(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO) == "yes")
            require(text(MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO) != "yes")
            val duration = text(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0
            require(duration > 0)
            val title = text(MediaMetadataRetriever.METADATA_KEY_TITLE)
                ?: filename?.substringBeforeLast('.')?.take(512)?.takeIf(String::isNotBlank) ?: id.take(12)
            val artist = text(MediaMetadataRetriever.METADATA_KEY_ARTIST).orEmpty()
            val albumArtist = text(MediaMetadataRetriever.METADATA_KEY_ALBUMARTIST)
            val album = text(MediaMetadataRetriever.METADATA_KEY_ALBUM)
            reader.embeddedPicture?.let { picture ->
                runCatching { saveArtwork(id, picture) }
            }
            return JSONObject().put("id", id).put("item_id", id).put("title", title).put("artist", artist)
                .put("album", album).put("album_artist", albumArtist)
                .put("artist_id", if (artist.isBlank()) null else catalogId(artist))
                .put("album_id", album?.let { catalogId("${albumArtist ?: artist}\u0000$it") })
                .put("track_number", number(MediaMetadataRetriever.METADATA_KEY_CD_TRACK_NUMBER))
                .put("disc_number", number(MediaMetadataRetriever.METADATA_KEY_DISC_NUMBER))
                .put("year", number(MediaMetadataRetriever.METADATA_KEY_YEAR))
                .put("genre", text(MediaMetadataRetriever.METADATA_KEY_GENRE))
                .put("duration", duration / 1000.0).put("file_size", source.length())
                .put("added_at", Instant.now().toString())
        } finally {
            reader.release()
        }
    }

    private fun saveArtwork(id: String, picture: ByteArray) {
        if (picture.size > 16 * 1024 * 1024) return
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(picture, 0, picture.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / sample > 768) sample *= 2
        val options = BitmapFactory.Options().apply { inSampleSize = sample }
        val bitmap = BitmapFactory.decodeByteArray(picture, 0, picture.size, options) ?: return
        try {
            check(artwork.isDirectory || artwork.mkdirs())
            val file = AtomicFile(File(artwork, "$id.jpg"))
            val output = file.startWrite()
            try {
                check(bitmap.compress(Bitmap.CompressFormat.JPEG, 86, output))
                file.finishWrite(output)
            } catch (error: Exception) {
                file.failWrite(output)
                throw error
            }
        } finally {
            bitmap.recycle()
        }
    }

    private fun catalogId(value: String) = java.util.UUID.nameUUIDFromBytes(value.toByteArray(Charsets.UTF_8)).toString()
}
