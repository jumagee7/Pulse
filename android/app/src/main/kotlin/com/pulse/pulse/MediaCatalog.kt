package com.pulse.pulse

import android.content.ContentUris
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.util.Size
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.MessageDigest
import kotlin.math.min
import kotlin.math.roundToInt

object MediaCatalog {
    // Album art is shared by many tracks. Cache it by album-art URI so a
    // library list does not reopen and decode the same cover for every row.
    private const val MEMORY_CACHE_KB = 24 * 1024
    private const val DISK_CACHE_MAX_BYTES = 96L * 1024L * 1024L
    private val artworkLock = Any()
    private var cacheWriteCount = 0

    // Resized cover bytes stay in memory for repeated row builds.
    private val artworkMemoryCache = object : LruCache<String, ByteArray>(MEMORY_CACHE_KB) {
        override fun sizeOf(key: String, value: ByteArray): Int =
            (value.size / 1024).coerceAtLeast(1)
    }

    // Album-art URIs are shared across tracks; keep their source bytes too.
    private val albumArtworkCache = object : LruCache<String, ByteArray>(8 * 1024) {
        override fun sizeOf(key: String, value: ByteArray): Int =
            (value.size / 1024).coerceAtLeast(1)
    }

    private fun artworkCacheKey(
        artworkUri: String?,
        mediaUri: String?,
        preferExactArtwork: Boolean,
    ): String {
        val identity = "v2|${artworkUri.orEmpty()}|${mediaUri.orEmpty()}|$preferExactArtwork"
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(identity.toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { "%02x".format(it) }
    }

    private fun cachedArtwork(context: Context, key: String): ByteArray? {
        artworkMemoryCache.get(key)?.let { return it }
        val file = File(File(context.cacheDir, "pulse_artwork"), "$key.bin")
        if (!file.isFile || file.length() <= 0L) return null
        return try {
            val bytes = file.readBytes()
            if (bytes.isEmpty()) return null
            artworkMemoryCache.put(key, bytes)
            file.setLastModified(System.currentTimeMillis())
            bytes
        } catch (error: Exception) {
            null
        }
    }

    private fun cacheArtwork(context: Context, key: String, bytes: ByteArray) {
        if (bytes.isEmpty()) return
        artworkMemoryCache.put(key, bytes)
        val directory = File(context.cacheDir, "pulse_artwork")
        if (!directory.exists() && !directory.mkdirs()) return
        val destination = File(directory, "$key.bin")
        val temporary = File(directory, "$key.tmp")
        try {
            synchronized(artworkLock) {
                temporary.writeBytes(bytes)
                if (!temporary.renameTo(destination)) {
                    temporary.copyTo(destination, overwrite = true)
                    temporary.delete()
                }
                cacheWriteCount++
                if (cacheWriteCount % 12 == 0) trimArtworkDiskCache(directory)
            }
        } catch (error: Exception) {
            temporary.delete()
        }
    }

    private fun trimArtworkDiskCache(directory: File) {
        val files = directory.listFiles()?.filter { it.isFile && it.extension == "bin" }
            ?: return
        var total = files.sumOf { it.length() }
        if (total <= DISK_CACHE_MAX_BYTES) return
        for (file in files.sortedBy { it.lastModified() }) {
            if (total <= DISK_CACHE_MAX_BYTES) break
            val length = file.length()
            if (file.delete()) total -= length
        }
    }

    private fun audioCollection() =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            MediaStore.Audio.Media.getContentUri(MediaStore.VOLUME_EXTERNAL)
        } else {
            MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        }

    private fun videoCollection() =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL)
        } else {
            MediaStore.Video.Media.EXTERNAL_CONTENT_URI
        }

    fun loadArtwork(
        context: Context,
        artworkUri: String?,
        mediaUri: String?,
        preferExactArtwork: Boolean,
    ): ByteArray? {
        val cacheKey = artworkCacheKey(artworkUri, mediaUri, preferExactArtwork)
        cachedArtwork(context, cacheKey)?.let { return it }

        val resolved = if (preferExactArtwork) {
            // Exact mode returns only artwork embedded in this audio file.
            embeddedArtwork(context, mediaUri)?.let { scaledArtwork(it) }
        } else {
            // Preserve priority: embedded cover, MediaStore album art, thumbnail.
            embeddedArtwork(context, mediaUri)?.let { scaledArtwork(it) }
                ?: albumArtBytes(context, artworkUri)?.let { scaledArtwork(it) }
                ?: thumbnailArtwork(context, mediaUri)
        }
        resolved?.let { cacheArtwork(context, cacheKey, it) }
        return resolved
    }

    private fun albumArtBytes(context: Context, artworkUri: String?): ByteArray? {
        val raw = artworkUri ?: return null
        albumArtworkCache.get(raw)?.let { return it }
        val uri = raw.let(Uri::parse)
        return try {
            val bytes = context.contentResolver.openInputStream(uri)?.use { it.readBytes() }
                ?.takeIf { it.isNotEmpty() } ?: return null
            albumArtworkCache.put(raw, bytes)
            bytes
        } catch (error: Exception) {
            null
        }
    }

    private fun embeddedArtwork(context: Context, mediaUri: String?): ByteArray? {
        val raw = mediaUri?.takeIf { it.isNotBlank() } ?: return null
        val uri = Uri.parse(raw)
        val retriever = MediaMetadataRetriever()
        return try {
            // DownloadStore keeps its audio files in the app's private
            // downloads directory, represented as an absolute filesystem
            // path. MediaStore library entries arrive as content:// URIs.
            if (uri.scheme == null) {
                retriever.setDataSource(raw)
            } else {
                retriever.setDataSource(context, uri)
            }
            retriever.embeddedPicture?.takeIf { it.isNotEmpty() }
        } catch (error: Exception) {
            null
        } finally {
            retriever.release()
        }
    }

    private fun thumbnailArtwork(context: Context, mediaUri: String?): ByteArray? {
        val uri = mediaUri?.let(Uri::parse) ?: return null
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        return try {
            val bitmap = context.contentResolver.loadThumbnail(
                uri,
                Size(640, 640),
                null,
            ) ?: return null
            val output = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.JPEG, 92, output)
            bitmap.recycle()
            output.toByteArray().takeIf { it.isNotEmpty() }
        } catch (error: Exception) {
            null
        }
    }

    private fun scaledArtwork(bytes: ByteArray, maxDimension: Int = 768): ByteArray? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sampleSize = 1
        while (
            bounds.outWidth / sampleSize > maxDimension ||
            bounds.outHeight / sampleSize > maxDimension
        ) {
            sampleSize *= 2
        }
        val decoded = BitmapFactory.decodeByteArray(
            bytes,
            0,
            bytes.size,
            BitmapFactory.Options().apply { inSampleSize = sampleSize },
        ) ?: return null
        val scale = min(
            maxDimension.toFloat() / decoded.width,
            maxDimension.toFloat() / decoded.height,
        ).coerceAtMost(1f)
        val bitmap = if (scale < 1f) {
            Bitmap.createScaledBitmap(
                decoded,
                (decoded.width * scale).roundToInt().coerceAtLeast(1),
                (decoded.height * scale).roundToInt().coerceAtLeast(1),
                true,
            )
        } else {
            decoded
        }
        val output = ByteArrayOutputStream()
        val format = if (bitmap.hasAlpha()) {
            Bitmap.CompressFormat.PNG
        } else {
            Bitmap.CompressFormat.JPEG
        }
        bitmap.compress(format, 92, output)
        if (bitmap !== decoded) {
            decoded.recycle()
            bitmap.recycle()
        } else {
            decoded.recycle()
        }
        return output.toByteArray().takeIf { it.isNotEmpty() }
    }

    fun scanAudio(context: Context): List<Map<String, Any?>> {
        val collection = audioCollection()
        val projection = arrayOf(
            MediaStore.Audio.Media._ID,
            MediaStore.Audio.Media.TITLE,
            MediaStore.Audio.Media.ARTIST,
            MediaStore.Audio.Media.DURATION,
            MediaStore.Audio.Media.ALBUM_ID,
        )
        val rows = mutableListOf<Map<String, Any?>>()
        context.contentResolver.query(
            collection,
            projection,
            "${MediaStore.Audio.Media.MIME_TYPE} LIKE ?",
            arrayOf("audio/%"),
            "${MediaStore.Audio.Media.DATE_ADDED} DESC",
        )?.use { cursor ->
            val idColumn = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media._ID)
            val titleColumn = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.TITLE)
            val artistColumn = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ARTIST)
            val durationColumn = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DURATION)
            val albumIdColumn = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM_ID)
            while (cursor.moveToNext()) {
                val id = cursor.getLong(idColumn)
                val albumId = cursor.getLong(albumIdColumn)
                rows.add(
                    mapOf(
                        "id" to id.toString(),
                        "title" to cursor.getString(titleColumn).orEmpty().ifBlank { "Unknown title" },
                        "artist" to cursor.getString(artistColumn).orEmpty().ifBlank { "Unknown artist" },
                        "duration" to cursor.getLong(durationColumn),
                        "uri" to ContentUris.withAppendedId(collection, id).toString(),
                        "artworkUri" to if (albumId >= 0) {
                            Uri.withAppendedPath(
                                Uri.parse("content://media/external/audio/albumart"),
                                albumId.toString(),
                            ).toString()
                        } else {
                            null
                        },
                    )
                )
            }
        }
        return rows
    }

    fun loadVideoThumbnail(context: Context, rawUri: String, maxWidth: Int): ByteArray? {
        val uri = Uri.parse(rawUri)
        require(uri.scheme == "content" && uri.authority == "media") {
            "A MediaStore video URI is required."
        }
        val bitmap = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            context.contentResolver.loadThumbnail(uri, Size(maxWidth, maxWidth), null)
        } else {
            val retriever = MediaMetadataRetriever()
            try {
                retriever.setDataSource(context, uri)
                retriever.getFrameAtTime(1_000_000, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
            } finally {
                retriever.release()
            }
        } ?: return null
        return try {
            val output = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.JPEG, 86, output)
            output.toByteArray().takeIf { it.isNotEmpty() }
        } finally {
            bitmap.recycle()
        }
    }

    fun scanVideos(context: Context): List<Map<String, Any>> {
        val collection = videoCollection()
        val projection = arrayOf(
            MediaStore.Video.Media._ID,
            MediaStore.Video.Media.TITLE,
            MediaStore.Video.Media.DISPLAY_NAME,
            MediaStore.Video.Media.DURATION,
            MediaStore.Video.Media.WIDTH,
            MediaStore.Video.Media.HEIGHT,
        )
        val rows = mutableListOf<Map<String, Any>>()
        context.contentResolver.query(
            collection,
            projection,
            null,
            null,
            "${MediaStore.Video.Media.DATE_ADDED} DESC",
        )?.use { cursor ->
            val idColumn = cursor.getColumnIndexOrThrow(MediaStore.Video.Media._ID)
            val titleColumn = cursor.getColumnIndexOrThrow(MediaStore.Video.Media.TITLE)
            val nameColumn = cursor.getColumnIndexOrThrow(MediaStore.Video.Media.DISPLAY_NAME)
            val durationColumn = cursor.getColumnIndexOrThrow(MediaStore.Video.Media.DURATION)
            val widthColumn = cursor.getColumnIndexOrThrow(MediaStore.Video.Media.WIDTH)
            val heightColumn = cursor.getColumnIndexOrThrow(MediaStore.Video.Media.HEIGHT)
            while (cursor.moveToNext()) {
                val id = cursor.getLong(idColumn)
                rows.add(
                    mapOf(
                        "id" to id.toString(),
                        "title" to cursor.getString(titleColumn).orEmpty()
                            .ifBlank { cursor.getString(nameColumn).orEmpty() }
                            .ifBlank { "Untitled video" },
                        "duration" to cursor.getLong(durationColumn),
                        "width" to cursor.getInt(widthColumn),
                        "height" to cursor.getInt(heightColumn),
                        "uri" to ContentUris.withAppendedId(collection, id).toString(),
                    )
                )
            }
        }
        return rows
    }
}
