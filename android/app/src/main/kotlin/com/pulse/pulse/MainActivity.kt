package com.pulse.pulse

import android.app.Activity
import android.app.RecoverableSecurityException
import android.content.ClipData
import android.content.Intent
import android.content.IntentSender
import android.content.ContentValues
import android.os.Environment
import android.media.MediaScannerConnection
import java.io.File
import android.media.audiofx.Equalizer
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.MediaStore
import android.provider.Settings
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.math.roundToInt
import java.util.concurrent.Executors

class MainActivity : AudioServiceActivity() {
    private var pendingIncomingAudioIntent: Intent? = null

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        pendingIncomingAudioIntent = intent?.takeIf(::isSupportedAudioIntent)
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        pendingIncomingAudioIntent = intent.takeIf(::isSupportedAudioIntent)
    }

    private fun isSupportedAudioIntent(intent: Intent): Boolean =
        intent.action == Intent.ACTION_VIEW &&
            intent.data != null &&
            (intent.type?.startsWith("audio/") == true ||
                contentResolver.getType(intent.data!!)?.startsWith("audio/") == true)

    private var pendingDeleteResult: MethodChannel.Result? = null
    private var pendingDeleteRetryUri: Uri? = null
    private var pendingSystemSoundResult: MethodChannel.Result? = null
    private var pendingSystemSoundUri: Uri? = null
    private var pendingSystemSoundType: Int? = null
    private val artworkExecutor = Executors.newFixedThreadPool(4)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.pulse/media")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "androidSdkInt" -> result.success(android.os.Build.VERSION.SDK_INT)
                        "consumeIncomingAudioIntent" -> {
                            val incoming = pendingIncomingAudioIntent
                            pendingIncomingAudioIntent = null
                            if (incoming == null) {
                                result.success(null)
                            } else {
                                val uri = incoming.data
                                if (uri == null) {
                                    result.success(null)
                                } else {
                                    val mimeType = incoming.type
                                        ?: contentResolver.getType(uri)
                                        ?: "audio/*"
                                    var displayName = uri.lastPathSegment ?: "Audio file"
                                    try {
                                        contentResolver.query(
                                            uri,
                                            arrayOf(android.provider.OpenableColumns.DISPLAY_NAME),
                                            null,
                                            null,
                                            null,
                                        )?.use { cursor ->
                                            if (cursor.moveToFirst()) {
                                                val index = cursor.getColumnIndex(
                                                    android.provider.OpenableColumns.DISPLAY_NAME,
                                                )
                                                if (index >= 0) {
                                                    displayName = cursor.getString(index) ?: displayName
                                                }
                                            }
                                        }
                                    } catch (_: Exception) {
                                        // The URI title is best-effort; playback uses the granted URI.
                                    }
                                    result.success(
                                        mapOf(
                                            "uri" to uri.toString(),
                                            "mimeType" to mimeType,
                                            "title" to displayName.substringBeforeLast('.'),
                                        ),
                                    )
                                }
                            }
                        }
                        "publishAudio" -> {
                            val sourcePath = call.argument<String>("sourcePath")
                                ?: error("A source audio path is required.")
                            val title = call.argument<String>("title") ?: "Unknown title"
                            val artist = call.argument<String>("artist") ?: "Unknown artist"
                            val videoId = call.argument<String>("videoId") ?: System.currentTimeMillis().toString()
                            val mimeType = call.argument<String>("mimeType") ?: "audio/mp4"
                            result.success(publishAudio(sourcePath, title, artist, videoId, mimeType))
                        }
                        "isIgnoringBatteryOptimizations" ->
                            result.success(isIgnoringBatteryOptimizations())
                        "requestIgnoreBatteryOptimizations" ->
                            result.success(requestIgnoreBatteryOptimizations())
                        "openAppDetailsSettings" -> result.success(openAppDetailsSettings())
                        "copyForCast" -> {
                            val rawUri = call.argument<String>("uri")
                                ?: error("A media URI is required.")
                            val sourceUri = Uri.parse(rawUri)
                            require(sourceUri.scheme == "content") { "Only content URIs can be copied for casting." }
                            val castDir = java.io.File(cacheDir, "pulse_cast").apply { mkdirs() }
                            val mimeType = contentResolver.getType(sourceUri)
                            val extension = android.webkit.MimeTypeMap.getSingleton()
                                .getExtensionFromMimeType(mimeType)
                            val baseName = sourceUri.lastPathSegment?.substringBeforeLast('.') ?: "track"
                            val suffix = extension?.let { ".$it" } ?: ""
                            val destination = java.io.File(
                                castDir,
                                "${System.currentTimeMillis()}_${baseName}$suffix"
                            )
                            contentResolver.openInputStream(sourceUri).use { input ->
                                requireNotNull(input) { "Could not open the selected audio file." }
                                destination.outputStream().use { output -> input.copyTo(output) }
                            }
                            result.success(destination.absolutePath)
                        }
                        "scanAudio" -> result.success(MediaCatalog.scanAudio(this))
                        "scanVideos" -> result.success(MediaCatalog.scanVideos(this))
                        "loadVideoThumbnail" -> {
                            val rawUri = call.argument<String>("uri")
                                ?: error("A video media URI is required.")
                            val maxWidth = call.argument<Int>("maxWidth") ?: 360
                            artworkExecutor.execute {
                                try {
                                    val thumbnail = MediaCatalog.loadVideoThumbnail(
                                        this,
                                        rawUri,
                                        maxWidth.coerceIn(120, 1080),
                                    )
                                    runOnUiThread { result.success(thumbnail) }
                                } catch (error: Exception) {
                                    runOnUiThread {
                                        result.error("VIDEO_THUMBNAIL_FAILED", error.message, null)
                                    }
                                }
                            }
                        }
                        "loadArtwork" -> {
                            val uri = call.argument<String>("uri")
                            val mediaUri = call.argument<String>("mediaUri")
                            val preferExactArtwork =
                                call.argument<Boolean>("preferExactArtwork") ?: false
                            artworkExecutor.execute {
                                try {
                                    val artwork = MediaCatalog.loadArtwork(this, uri, mediaUri, preferExactArtwork)
                                    runOnUiThread { result.success(artwork) }
                                } catch (error: Exception) {
                                    runOnUiThread { result.error("ARTWORK_LOAD_FAILED", error.message, null) }
                                }
                            }
                        }
                        "deleteAudio" -> {
                            val uri = call.argument<String>("uri")?.let(Uri::parse)
                            if (
                                uri == null ||
                                uri.scheme != "content" ||
                                uri.authority != "media" ||
                                !uri.path.orEmpty().contains("/audio/")
                            ) {
                                result.error(
                                    "INVALID_MEDIA_URI",
                                    "A MediaStore audio URI is required.",
                                    null,
                                )
                            } else {
                                requestAudioDelete(uri, result)
                            }
                        }
                        "shareAudio" -> {
                            val uri = audioUri(call.argument<String>("uri"))
                            val shareIntent = Intent(Intent.ACTION_SEND).apply {
                                type = "audio/*"
                                putExtra(Intent.EXTRA_STREAM, uri)
                                clipData = ClipData.newUri(contentResolver, "Audio", uri)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                            startActivity(Intent.createChooser(shareIntent, "Share audio"))
                            result.success(null)
                        }
                        "setAudioAs" -> {
                            val uri = audioUri(call.argument<String>("uri"))
                            val soundType = when (call.argument<String>("type")) {
                                "ringtone" -> RingtoneManager.TYPE_RINGTONE
                                "alarm" -> RingtoneManager.TYPE_ALARM
                                "notification" -> RingtoneManager.TYPE_NOTIFICATION
                                else -> error("A ringtone, alarm, or notification type is required.")
                            }
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
                                !Settings.System.canWrite(this)
                            ) {
                                if (pendingSystemSoundResult != null) {
                                    result.error(
                                        "SYSTEM_SOUND_IN_PROGRESS",
                                        "A system sound permission request is already open.",
                                        null,
                                    )
                                } else {
                                    pendingSystemSoundResult = result
                                    pendingSystemSoundUri = uri
                                    pendingSystemSoundType = soundType
                                    try {
                                        startActivityForResult(
                                            Intent(
                                                Settings.ACTION_MANAGE_WRITE_SETTINGS,
                                                Uri.parse("package:$packageName"),
                                            ),
                                            SET_SYSTEM_SOUND_REQUEST_CODE,
                                        )
                                    } catch (error: Exception) {
                                        pendingSystemSoundResult = null
                                        pendingSystemSoundUri = null
                                        pendingSystemSoundType = null
                                        throw error
                                    }
                                }
                            } else {
                                RingtoneManager.setActualDefaultRingtoneUri(
                                    this,
                                    soundType,
                                    uri,
                                )
                                result.success(true)
                            }
                        }
                        else -> result.notImplemented()
                    }
                } catch (error: SecurityException) {
                    result.error("MEDIA_PERMISSION_DENIED", error.message, null)
                } catch (error: Exception) {
                    result.error("MEDIA_OPERATION_FAILED", error.message, null)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.pulse/updater")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "canInstallPackages" -> result.success(
                            Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                                packageManager.canRequestPackageInstalls()
                        )
                        "requestInstallPermission" -> {
                            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                                packageManager.canRequestPackageInstalls()
                            ) {
                                result.success(true)
                            } else {
                                startActivity(
                                    Intent(
                                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                        Uri.parse("package:$packageName"),
                                    ),
                                )
                                result.success(false)
                            }
                        }
                        "installApk" -> {
                            val path = call.argument<String>("path")
                                ?: error("The downloaded APK path is missing.")
                            val apk = File(path)
                            require(apk.isFile && apk.length() > 0) {
                                "The downloaded APK is missing or empty."
                            }
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                                !packageManager.canRequestPackageInstalls()
                            ) {
                                error("Allow Pulse to install apps in Android settings first.")
                            }
                            @Suppress("DEPRECATION")
                            val archive = packageManager.getPackageArchiveInfo(path, 0)
                                ?: error("Android could not read the downloaded APK.")
                            require(archive.packageName == packageName) {
                                "This APK is not a Pulse update."
                            }
                            @Suppress("DEPRECATION")
                            val installed = packageManager.getPackageInfo(packageName, 0)
                            val candidateCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                                archive.longVersionCode
                            } else {
                                @Suppress("DEPRECATION")
                                archive.versionCode.toLong()
                            }
                            val installedCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                                installed.longVersionCode
                            } else {
                                @Suppress("DEPRECATION")
                                installed.versionCode.toLong()
                            }
                            require(candidateCode > installedCode) {
                                "This APK is not newer than the installed Pulse version."
                            }
                            val apkUri = androidx.core.content.FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                apk,
                            )
                            val installIntent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(apkUri, "application/vnd.android.package-archive")
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(installIntent)
                            result.success(true)
                        }
                        else -> result.notImplemented()
                    }
                } catch (error: Exception) {
                    result.error("PULSE_UPDATE_FAILED", error.message ?: "Could not install the update.", null)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.pulse/widget")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "update" -> {
                        val values = call.arguments as? Map<*, *>
                        if (values == null) {
                            result.error(
                                "INVALID_WIDGET_DATA",
                                "Widget updates require a map of player state.",
                                null,
                            )
                        } else {
                            try {
                                PulseMusicWidget.updateFromFlutter(this, values)
                                result.success(null)
                            } catch (error: Exception) {
                                result.error(
                                    "WIDGET_UPDATE_FAILED",
                                    error.message ?: "Android widget update failed.",
                                    null,
                                )
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.pulse/equalizer",
        ).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "getParameters" -> {
                        val sessionId = call.argument<Int>("audioSessionId")
                            ?: error("An audio session ID is required.")
                        val equalizer = equalizerFor(sessionId)
                        val range = equalizer.bandLevelRange
                        val bands = (0 until equalizer.numberOfBands.toInt()).map { index ->
                            val frequencyRange = equalizer.getBandFreqRange(index.toShort())
                            mapOf(
                                "index" to index,
                                "lowerFrequency" to frequencyRange[0] / 1000.0,
                                "upperFrequency" to frequencyRange[1] / 1000.0,
                                "centerFrequency" to equalizer.getCenterFreq(index.toShort()) / 1000.0,
                                "gain" to equalizer.getBandLevel(index.toShort()) / 100.0,
                            )
                        }
                        result.success(
                            mapOf(
                                "enabled" to equalizer.enabled,
                                "minDecibels" to range[0] / 100.0,
                                "maxDecibels" to range[1] / 100.0,
                                "bands" to bands,
                            ),
                        )
                    }
                    "setEnabled" -> {
                        val sessionId = call.argument<Int>("audioSessionId")
                            ?: error("An audio session ID is required.")
                        val enabled = call.argument<Boolean>("enabled")
                            ?: error("An equalizer enabled state is required.")
                        equalizerFor(sessionId).enabled = enabled
                        result.success(null)
                    }
                    "setBandGain" -> {
                        val sessionId = call.argument<Int>("audioSessionId")
                            ?: error("An audio session ID is required.")
                        val bandIndex = call.argument<Int>("bandIndex")
                            ?: error("An equalizer band index is required.")
                        val gain = call.argument<Double>("gain")
                            ?: error("An equalizer gain is required.")
                        val equalizer = equalizerFor(sessionId)
                        val range = equalizer.bandLevelRange
                        val level = (gain * 100.0)
                            .roundToInt()
                            .coerceIn(range[0].toInt(), range[1].toInt())
                        equalizer.setBandLevel(bandIndex.toShort(), level.toShort())
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (error: IllegalArgumentException) {
                result.error("INVALID_EQUALIZER_ARGUMENT", error.message, null)
            } catch (error: Exception) {
                result.error(
                    "EQUALIZER_OPERATION_FAILED",
                    error.message ?: "Android equalizer operation failed.",
                    null,
                )
            }
        }
    }


    private fun publishAudio(
        sourcePath: String,
        title: String,
        artist: String,
        videoId: String,
        mimeType: String,
    ): String {
        val source = File(sourcePath)
        require(source.isFile && source.length() > 0) { "Downloaded audio file is missing or empty." }
        val safeTitle = title.replace(Regex("""[\\/:*?"<>|]"""), "_").trim().ifBlank { "Unknown title" }
        val safeArtist = artist.replace(Regex("""[\\/:*?"<>|]"""), "_").trim().ifBlank { "Unknown artist" }
        val extension = if (mimeType.contains("webm", ignoreCase = true)) "webm" else "m4a"
        val displayName = "$safeTitle - $safeArtist [$videoId].$extension"

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Audio.Media.DISPLAY_NAME, displayName)
                put(MediaStore.Audio.Media.TITLE, title)
                put(MediaStore.Audio.Media.ARTIST, artist)
                put(MediaStore.Audio.Media.MIME_TYPE, mimeType)
                put(MediaStore.Audio.Media.RELATIVE_PATH, Environment.DIRECTORY_MUSIC + "/Pulse")
                put(MediaStore.Audio.Media.IS_MUSIC, 1)
                put(MediaStore.Audio.Media.IS_PENDING, 1)
            }
            val uri = contentResolver.insert(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, values)
                ?: error("Android could not create the shared music file.")
            try {
                contentResolver.openOutputStream(uri, "w")?.use { output ->
                    source.inputStream().use { input -> input.copyTo(output) }
                } ?: error("Android could not open the shared music file.")
                val published = ContentValues().apply {
                    put(MediaStore.Audio.Media.IS_PENDING, 0)
                }
                contentResolver.update(uri, published, null, null)
                return uri.toString()
            } catch (error: Exception) {
                contentResolver.delete(uri, null, null)
                throw error
            }
        }

        val musicDirectory = File(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MUSIC),
            "Pulse",
        )
        if (!musicDirectory.exists() && !musicDirectory.mkdirs()) {
            error("Could not create the Music/Pulse folder.")
        }
        val destination = File(musicDirectory, displayName)
        source.inputStream().use { input ->
            destination.outputStream().use { output -> input.copyTo(output) }
        }
        MediaScannerConnection.scanFile(this, arrayOf(destination.absolutePath), arrayOf(mimeType), null)
        return destination.absolutePath
    }

    private fun isIgnoringBatteryOptimizations(): Boolean =
        getSystemService(PowerManager::class.java)
            ?.isIgnoringBatteryOptimizations(packageName) == true

    private fun openAppDetailsSettings(): Boolean = try {
        startActivity(
            Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:$packageName"),
            ),
        )
        true
    } catch (error: Exception) {
        false
    }

    private fun requestIgnoreBatteryOptimizations(): Boolean {
        val powerManager = getSystemService(PowerManager::class.java) ?: return false
        if (powerManager.isIgnoringBatteryOptimizations(packageName)) return true
        return try {
            startActivity(
                Intent(
                    Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                    Uri.parse("package:$packageName"),
                ),
            )
            true
        } catch (error: Exception) {
            try {
                startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                true
            } catch (fallbackError: Exception) {
                false
            }
        }
    }

    private fun equalizerFor(sessionId: Int): Equalizer {
        require(sessionId > 0) { "A valid audio session ID is required." }
        if (equalizerSessionId == sessionId) {
            equalizer?.let { return it }
        }
        equalizer?.release()
        equalizer = null
        equalizerSessionId = null
        val instance = Equalizer(0, sessionId)
        equalizer = instance
        equalizerSessionId = sessionId
        return instance
    }

    private fun requestAudioDelete(uri: Uri, result: MethodChannel.Result) {
        if (pendingDeleteResult != null) {
            result.error("DELETE_IN_PROGRESS", "A delete request is already open.", null)
            return
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val request = MediaStore.createDeleteRequest(contentResolver, listOf(uri))
            launchDeleteConfirmation(request.intentSender, result)
            return
        }

        try {
            result.success(contentResolver.delete(uri, null, null) > 0)
        } catch (error: RecoverableSecurityException) {
            launchDeleteConfirmation(
                error.userAction.actionIntent.intentSender,
                result,
                retryUri = uri,
            )
        }
    }

    private fun launchDeleteConfirmation(
        intentSender: IntentSender,
        result: MethodChannel.Result,
        retryUri: Uri? = null,
    ) {
        pendingDeleteResult = result
        pendingDeleteRetryUri = retryUri
        try {
            startIntentSenderForResult(
                intentSender,
                DELETE_AUDIO_REQUEST_CODE,
                null,
                0,
                0,
                0,
            )
        } catch (error: IntentSender.SendIntentException) {
            pendingDeleteResult = null
            pendingDeleteRetryUri = null
            result.error("DELETE_REQUEST_FAILED", error.message, null)
        }
    }

    @Deprecated("Deprecated in Android, retained for MediaStore delete consent")
    override fun onActivityResult(
        requestCode: Int,
        resultCode: Int,
        data: Intent?,
    ) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == SET_SYSTEM_SOUND_REQUEST_CODE) {
            val result = pendingSystemSoundResult ?: return
            val uri = pendingSystemSoundUri
            val soundType = pendingSystemSoundType
            pendingSystemSoundResult = null
            pendingSystemSoundUri = null
            pendingSystemSoundType = null
            if (uri == null || soundType == null ||
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
                !Settings.System.canWrite(this)
            ) {
                result.success(false)
                return
            }
            try {
                RingtoneManager.setActualDefaultRingtoneUri(this, soundType, uri)
                result.success(true)
            } catch (error: Exception) {
                result.error("SET_SYSTEM_SOUND_FAILED", error.message, null)
            }
            return
        }
        if (requestCode != DELETE_AUDIO_REQUEST_CODE) return
        val result = pendingDeleteResult ?: return
        val retryUri = pendingDeleteRetryUri
        pendingDeleteResult = null
        pendingDeleteRetryUri = null
        if (resultCode != Activity.RESULT_OK) {
            result.success(false)
            return
        }
        if (retryUri == null) {
            result.success(true)
            return
        }
        try {
            result.success(contentResolver.delete(retryUri, null, null) > 0)
        } catch (error: Exception) {
            result.error("DELETE_FAILED", error.message, null)
        }
    }

    private fun audioUri(value: String?): Uri {
        val uri = value?.let(Uri::parse)
        require(
            uri != null &&
                uri.scheme == "content" &&
                uri.authority == "media" &&
                uri.path.orEmpty().contains("/audio/"),
        ) { "A MediaStore audio URI is required." }
        return uri
    }

    private companion object {
        const val DELETE_AUDIO_REQUEST_CODE = 4107
        const val SET_SYSTEM_SOUND_REQUEST_CODE = 4108
        var equalizerSessionId: Int? = null
        var equalizer: Equalizer? = null
    }
}
