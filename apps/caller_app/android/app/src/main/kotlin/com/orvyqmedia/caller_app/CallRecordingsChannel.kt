package com.orvyqmedia.caller_app

import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * Read-only access to the call recordings that the phone's OWN dialer saves
 * (Android does not let third-party apps record calls themselves).
 *
 * This channel never records audio and never browses freely: Dart asks for the
 * audio files that MediaStore indexed inside a short time window around one
 * lead call, picks the dialer recording for that call, and asks for a private
 * cache copy of that single file so it can be uploaded. All matching rules live
 * in Dart (lib/data/services/call_recording_matcher.dart).
 */
class CallRecordingsChannel(private val context: Context) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL = "com.orvyqmedia.caller_app/call_recordings"
        private const val CACHE_DIR = "call_recordings"
        private const val MAX_RESULTS = 200
    }

    private val executor: ExecutorService = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "sdkInt" -> result.success(Build.VERSION.SDK_INT)
            "hasPermission" -> result.success(hasReadAudioPermission())
            "listAudio" -> {
                val fromMs = call.argument<Number>("fromMs")?.toLong()
                val toMs = call.argument<Number>("toMs")?.toLong()
                if (fromMs == null || toMs == null || toMs < fromMs) {
                    result.error("BAD_ARGS", "fromMs and toMs are required", null)
                    return
                }
                if (!hasReadAudioPermission()) {
                    result.error("NO_PERMISSION", "Audio file permission not granted", null)
                    return
                }
                runInBackground(result) { listAudio(fromMs, toMs) }
            }
            "copyToCache" -> {
                val uri = call.argument<String>("uri")
                val fileName = call.argument<String>("fileName")
                if (uri.isNullOrBlank() || fileName.isNullOrBlank()) {
                    result.error("BAD_ARGS", "uri and fileName are required", null)
                    return
                }
                if (!hasReadAudioPermission()) {
                    result.error("NO_PERMISSION", "Audio file permission not granted", null)
                    return
                }
                runInBackground(result) { copyToCache(uri, fileName) }
            }
            else -> result.notImplemented()
        }
    }

    private fun hasReadAudioPermission(): Boolean {
        val permission = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.READ_MEDIA_AUDIO
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }
        return context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
    }

    private fun runInBackground(result: MethodChannel.Result, work: () -> Any?) {
        executor.execute {
            try {
                val value = work()
                mainHandler.post { result.success(value) }
            } catch (e: SecurityException) {
                mainHandler.post { result.error("NO_PERMISSION", e.message, null) }
            } catch (e: Exception) {
                mainHandler.post { result.error("FAILED", e.message ?: e.javaClass.simpleName, null) }
            }
        }
    }

    /** Audio files added or modified between [fromMs] and [toMs] (epoch millis). */
    private fun listAudio(fromMs: Long, toMs: Long): List<Map<String, Any?>> {
        val collection: Uri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            MediaStore.Audio.Media.getContentUri(MediaStore.VOLUME_EXTERNAL)
        } else {
            MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        }

        val columns = mutableListOf(
            MediaStore.Audio.Media._ID,
            MediaStore.Audio.Media.DISPLAY_NAME,
            MediaStore.Audio.Media.SIZE,
            MediaStore.Audio.Media.DURATION,
            MediaStore.Audio.Media.MIME_TYPE,
            MediaStore.Audio.Media.DATE_ADDED,
            MediaStore.Audio.Media.DATE_MODIFIED,
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            columns.add(MediaStore.Audio.Media.RELATIVE_PATH)
        } else {
            @Suppress("DEPRECATION")
            columns.add(MediaStore.Audio.Media.DATA)
        }

        // DATE_ADDED / DATE_MODIFIED are stored in seconds.
        val fromSec = (fromMs / 1000).toString()
        val toSec = (toMs / 1000).toString()
        var selection = "((${MediaStore.Audio.Media.DATE_ADDED} BETWEEN ? AND ?) OR " +
            "(${MediaStore.Audio.Media.DATE_MODIFIED} BETWEEN ? AND ?))"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            selection += " AND ${MediaStore.Audio.Media.IS_PENDING} = 0"
        }
        val args = arrayOf(fromSec, toSec, fromSec, toSec)
        val sort = "${MediaStore.Audio.Media.DATE_ADDED} DESC"

        val out = mutableListOf<Map<String, Any?>>()
        context.contentResolver.query(collection, columns.toTypedArray(), selection, args, sort)?.use { c ->
            val idCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media._ID)
            val nameCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DISPLAY_NAME)
            val sizeCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.SIZE)
            val durationCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DURATION)
            val mimeCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.MIME_TYPE)
            val addedCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DATE_ADDED)
            val modifiedCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DATE_MODIFIED)
            val pathCol = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                c.getColumnIndexOrThrow(MediaStore.Audio.Media.RELATIVE_PATH)
            } else {
                @Suppress("DEPRECATION")
                c.getColumnIndexOrThrow(MediaStore.Audio.Media.DATA)
            }

            while (c.moveToNext() && out.size < MAX_RESULTS) {
                val id = c.getLong(idCol)
                val rawPath = c.getString(pathCol) ?: ""
                val relativePath = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    rawPath
                } else {
                    // Legacy absolute path -> folder relative to the storage root.
                    File(rawPath).parent?.substringAfter("/emulated/0/", "")?.let { "$it/" } ?: ""
                }
                out.add(
                    mapOf(
                        "uri" to ContentUris.withAppendedId(collection, id).toString(),
                        "displayName" to (c.getString(nameCol) ?: ""),
                        "relativePath" to relativePath,
                        "sizeBytes" to c.getLong(sizeCol),
                        "durationMs" to c.getLong(durationCol),
                        "mimeType" to (c.getString(mimeCol) ?: ""),
                        "dateAddedMs" to c.getLong(addedCol) * 1000,
                        "dateModifiedMs" to c.getLong(modifiedCol) * 1000,
                    )
                )
            }
        }
        return out
    }

    /** Copies one recording into the app's private cache and returns the file path. */
    private fun copyToCache(uri: String, fileName: String): String {
        val safeName = fileName.replace(Regex("[^A-Za-z0-9._-]"), "_").take(80)
        val dir = File(context.cacheDir, CACHE_DIR).apply { mkdirs() }
        val target = File(dir, safeName)
        val input = context.contentResolver.openInputStream(Uri.parse(uri))
            ?: throw IllegalStateException("Recording could not be opened")
        input.use { source ->
            target.outputStream().use { sink -> source.copyTo(sink) }
        }
        return target.absolutePath
    }
}
