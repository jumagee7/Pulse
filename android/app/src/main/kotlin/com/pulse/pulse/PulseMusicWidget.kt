package com.pulse.pulse

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.BroadcastReceiver.PendingResult
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.res.ColorStateList
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.net.Uri
import androidx.core.content.ContextCompat
import androidx.core.graphics.ColorUtils
import android.os.Bundle
import android.support.v4.media.MediaBrowserCompat
import android.support.v4.media.MediaMetadataCompat
import android.support.v4.media.session.MediaControllerCompat
import android.support.v4.media.session.PlaybackStateCompat
import android.util.Log
import android.view.KeyEvent
import android.widget.RemoteViews
import java.io.FileOutputStream
import java.io.IOException
import java.net.URL

class PulseMusicWidget : AppWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        appWidgetIds.forEach { updateWidget(context, appWidgetManager, it) }
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) {
        updateWidget(context, appWidgetManager, appWidgetId)
    }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        when (intent.action) {
            ACTION_CONTROL -> intent.getStringExtra(EXTRA_CONTROL)?.let {
                dispatchControl(context, it, goAsync())
            }
        }
    }

    companion object {
        private const val TAG = "PulseMusicWidget"
        private const val PREFS = "pulse_music_widget"
        private const val ARTWORK_FILE = "pulse_widget_artwork"
        private const val ACTION_CONTROL = "com.pulse.pulse.WIDGET_CONTROL"
        private const val EXTRA_CONTROL = "control"
        private const val ACTION_OPEN = "com.pulse.pulse.WIDGET_OPEN"
        private const val CONTROL_SHUFFLE = "shuffle"
        private const val CONTROL_REPEAT = "repeat"
        private const val CONTROL_PLAY_PAUSE = "play_pause"
        private const val CONTROL_PREVIOUS = "previous"
        private const val CONTROL_NEXT = "next"
        private var cachedArtwork: Bitmap? = null
        private var cachedArtworkModified = 0L
        private var cachedArtworkLength = 0L

        fun updateFromFlutter(context: Context, values: Map<*, *>) {
            val preferences = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val editor = preferences.edit()
                .putString("title", values["title"] as? String ?: "")
                .putString("artist", values["artist"] as? String ?: "")
                .putBoolean("playing", values["playing"] as? Boolean ?: false)
                .putBoolean("shuffle", values["shuffle"] as? Boolean ?: false)
                .putInt("repeat", values["repeat"] as? Int ?: 0)
                .putInt("accent", (values["accent"] as? Number)?.toInt() ?: DEFAULT_ACCENT)
                .putLong("position", (values["position"] as? Number)?.toLong() ?: 0L)
                .putLong("duration", (values["duration"] as? Number)?.toLong() ?: 0L)

            val artworkUri = values["artworkUri"] as? String
            val previousArtworkUri = preferences.getString("artworkUri", null)
            val artwork = values["artwork"] as? ByteArray
            val artworkChanged = values["artworkChanged"] as? Boolean ?: false
            if (
                artworkChanged ||
                artworkUri != previousArtworkUri ||
                (artwork != null && !context.getFileStreamPath(ARTWORK_FILE).exists())
            ) {
                cachedArtwork = null
                cachedArtworkModified = 0L
                cachedArtworkLength = 0L
                if (artwork == null) {
                    context.deleteFile(ARTWORK_FILE)
                } else {
                    try {
                        FileOutputStream(context.getFileStreamPath(ARTWORK_FILE)).use {
                            it.write(artwork)
                        }
                    } catch (error: IOException) {
                        Log.w(TAG, "Could not cache widget artwork.", error)
                        context.deleteFile(ARTWORK_FILE)
                        throw error
                    }
                }
            }
            editor.putString("artworkUri", artworkUri).apply()

            val manager = AppWidgetManager.getInstance(context)
            val component = ComponentName(context, PulseMusicWidget::class.java)
            manager.getAppWidgetIds(component).forEach { updateWidget(context, manager, it) }
        }

        private fun updateWidget(
            context: Context,
            manager: AppWidgetManager,
            widgetId: Int,
        ) {
            val preferences = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val options = manager.getAppWidgetOptions(widgetId)
            val minWidth = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0)
            val minHeight = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 0)
            val isSlim = minHeight in 1 until 100
            val isExpanded = minWidth >= 280 && minHeight >= 140
            val layout = when {
                isSlim -> R.layout.pulse_widget_slim
                isExpanded -> R.layout.pulse_widget_expanded
                else -> R.layout.pulse_widget_compact
            }
            val views = RemoteViews(context.packageName, layout)
            val storedAccent = preferences.getInt("accent", DEFAULT_ACCENT)
            val accent = dynamicColor(
                context,
                android.R.color.system_accent1_600,
                storedAccent,
            )
            val primaryText = Color.WHITE
            val secondaryText = ColorUtils.setAlphaComponent(Color.WHITE, 0xCC)
            val title = preferences.getString("title", "").orEmpty()
            val artist = preferences.getString("artist", "").orEmpty()
            val playing = preferences.getBoolean("playing", false)
            val shuffle = preferences.getBoolean("shuffle", false)
            val repeat = preferences.getInt("repeat", 0)
            val duration = preferences.getLong("duration", 0L)
            val position = preferences.getLong("position", 0L)

            views.setTextViewText(R.id.widget_title, title.ifBlank { "Nothing playing" })
            views.setTextViewText(R.id.widget_artist, artist.ifBlank { "Open Pulse to choose a song" })
            views.setTextColor(R.id.widget_title, primaryText)
            views.setTextColor(R.id.widget_artist, secondaryText)
            views.setImageViewResource(
                R.id.widget_play,
                if (playing) R.drawable.pulse_widget_pause else R.drawable.pulse_widget_play,
            )
            views.setImageViewResource(R.id.widget_previous, R.drawable.pulse_widget_previous)
            views.setImageViewResource(R.id.widget_next, R.drawable.pulse_widget_next)
            views.setInt(R.id.widget_play, "setColorFilter", Color.WHITE)
            views.setInt(R.id.widget_previous, "setColorFilter", accent)
            views.setInt(R.id.widget_next, "setColorFilter", accent)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                views.setColorStateList(
                    R.id.widget_play,
                    "setBackgroundTintList",
                    ColorStateList.valueOf(accent),
                )
                // Material 3 tonal surfaces keep secondary controls subtle
                // while matching the phone's dynamic wallpaper palette.
                val tonalControl = ColorStateList.valueOf(
                    ColorUtils.setAlphaComponent(accent, 0x2B),
                )
                views.setColorStateList(
                    R.id.widget_previous,
                    "setBackgroundTintList",
                    tonalControl,
                )
                views.setColorStateList(
                    R.id.widget_next,
                    "setBackgroundTintList",
                    tonalControl,
                )
            }

            val bitmap = readArtwork(context)
            if (bitmap != null) {
                views.setImageViewBitmap(R.id.widget_artwork, bitmap)
            } else {
                views.setImageViewResource(R.id.widget_artwork, R.drawable.ic_launcher_monochrome)
            }

            if (isExpanded) {
                views.setImageViewResource(R.id.widget_shuffle, R.drawable.pulse_widget_shuffle)
                views.setImageViewResource(R.id.widget_repeat, R.drawable.pulse_widget_repeat)
                views.setTextColor(R.id.widget_elapsed, secondaryText)
                views.setTextColor(R.id.widget_duration, secondaryText)
                views.setInt(
                    R.id.widget_shuffle,
                    "setColorFilter",
                    if (shuffle) {
                        accent
                    } else {
                        ColorUtils.setAlphaComponent(accent, 0x8C)
                    },
                )
                views.setInt(
                    R.id.widget_repeat,
                    "setColorFilter",
                    if (repeat != 0) {
                        accent
                    } else {
                        ColorUtils.setAlphaComponent(accent, 0x8C)
                    },
                )
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    val tonalControl = ColorStateList.valueOf(
                        ColorUtils.setAlphaComponent(accent, 0x2B),
                    )
                    views.setColorStateList(
                        R.id.widget_shuffle,
                        "setBackgroundTintList",
                        tonalControl,
                    )
                    views.setColorStateList(
                        R.id.widget_repeat,
                        "setBackgroundTintList",
                        tonalControl,
                    )
                    views.setColorStateList(
                        R.id.widget_progress,
                        "setProgressTintList",
                        ColorStateList.valueOf(accent),
                    )
                    views.setColorStateList(
                        R.id.widget_progress,
                        "setProgressBackgroundTintList",
                        ColorStateList.valueOf(
                            ColorUtils.setAlphaComponent(Color.WHITE, 0x55),
                        ),
                    )
                }
                views.setProgressBar(
                    R.id.widget_progress,
                    1000,
                    if (duration > 0) ((position.coerceAtLeast(0L).toDouble() / duration) * 1000).toInt().coerceIn(0, 1000) else 0,
                    false,
                )
                views.setTextViewText(R.id.widget_elapsed, formatTime(position))
                views.setTextViewText(R.id.widget_duration, formatTime(duration))
            }

            setOpenIntent(context, views, R.id.widget_root, widgetId)
            setOpenIntent(context, views, R.id.widget_artwork, widgetId)
            // Use Android's native media-button receiver for the three
            // transport controls. This is the most reliable path when the
            // playback service is already alive or must be started from cold.
            setMediaButtonIntent(
                context, views, R.id.widget_previous, widgetId,
                KeyEvent.KEYCODE_MEDIA_PREVIOUS,
            )
            setMediaButtonIntent(
                context, views, R.id.widget_play, widgetId,
                KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE,
            )
            setMediaButtonIntent(
                context, views, R.id.widget_next, widgetId,
                KeyEvent.KEYCODE_MEDIA_NEXT,
            )
            if (isExpanded) {
                setControlIntent(context, views, R.id.widget_shuffle, widgetId, CONTROL_SHUFFLE)
                setControlIntent(context, views, R.id.widget_repeat, widgetId, CONTROL_REPEAT)
            }
            manager.updateAppWidget(widgetId, views)
        }

        private fun setOpenIntent(context: Context, views: RemoteViews, viewId: Int, widgetId: Int) {
            val intent = Intent(context, MainActivity::class.java).apply {
                action = ACTION_OPEN
                flags = Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            }
            val pendingIntent = PendingIntent.getActivity(
                context,
                widgetId * 100 + viewId,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            views.setOnClickPendingIntent(viewId, pendingIntent)
        }

        private fun setControlIntent(
            context: Context,
            views: RemoteViews,
            viewId: Int,
            widgetId: Int,
            control: String,
        ) {
            val intent = Intent(context, PulseMusicWidget::class.java).apply {
                action = ACTION_CONTROL
                putExtra(EXTRA_CONTROL, control)
                data = android.net.Uri.parse("pulse-widget://$widgetId/$control")
            }
            val pendingIntent = PendingIntent.getBroadcast(
                context,
                widgetId * 100 + viewId,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            views.setOnClickPendingIntent(viewId, pendingIntent)
        }

        private fun setMediaButtonIntent(
            context: Context,
            views: RemoteViews,
            viewId: Int,
            widgetId: Int,
            keyCode: Int,
        ) {
            val intent = Intent(Intent.ACTION_MEDIA_BUTTON).apply {
                component = ComponentName(
                    context,
                    "com.ryanheise.audioservice.MediaButtonReceiver",
                )
                putExtra(
                    Intent.EXTRA_KEY_EVENT,
                    KeyEvent(KeyEvent.ACTION_DOWN, keyCode),
                )
                data = android.net.Uri.parse("pulse-widget://$widgetId/key/$keyCode")
            }
            val pendingIntent = PendingIntent.getBroadcast(
                context,
                widgetId * 100 + viewId,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            views.setOnClickPendingIntent(viewId, pendingIntent)
        }

        private fun readArtwork(context: Context): Bitmap? {
            val file = context.getFileStreamPath(ARTWORK_FILE)
            if (!file.exists()) {
                cachedArtwork = null
                cachedArtworkModified = 0L
                cachedArtworkLength = 0L
                return null
            }
            if (
                cachedArtwork != null &&
                file.lastModified() == cachedArtworkModified &&
                file.length() == cachedArtworkLength
            ) {
                return cachedArtwork
            }
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(file.absolutePath, bounds)
            var sampleSize = 1
            while (bounds.outWidth / sampleSize > 320 || bounds.outHeight / sampleSize > 320) {
                sampleSize *= 2
            }
            cachedArtwork = BitmapFactory.decodeFile(
                file.absolutePath,
                BitmapFactory.Options().apply { inSampleSize = sampleSize },
            )
            cachedArtworkModified = file.lastModified()
            cachedArtworkLength = file.length()
            return cachedArtwork
        }

        private fun dynamicColor(
            context: Context,
            @androidx.annotation.ColorRes colorRes: Int,
            fallback: Int,
        ): Int = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            ContextCompat.getColor(context, colorRes)
        } else {
            fallback
        }

        private fun formatTime(milliseconds: Long): String {
            val seconds = (milliseconds.coerceAtLeast(0L) / 1000)
            return "%d:%02d".format(seconds / 60, seconds % 60)
        }

        private fun dispatchControl(
            context: Context,
            control: String,
            pendingResult: PendingResult,
        ) {
            lateinit var browser: MediaBrowserCompat
            val callback = object : MediaBrowserCompat.ConnectionCallback() {
                override fun onConnected() {
                    val controller = try {
                        MediaControllerCompat(context, browser.sessionToken)
                    } catch (error: Exception) {
                        Log.e(TAG, "Could not create the Pulse media controller.", error)
                        browser.disconnect()
                        pendingResult.finish()
                        return
                    }
                    val sessionCallback = object : MediaControllerCompat.Callback() {
                        override fun onMetadataChanged(metadata: MediaMetadataCompat?) {
                            updateWidgetFromController(context, controller)
                        }

                        override fun onPlaybackStateChanged(state: PlaybackStateCompat?) {
                            updateWidgetFromController(context, controller)
                        }
                    }
                    try {
                        controller.registerCallback(sessionCallback)
                        val controls = controller.transportControls
                        when (control) {
                            CONTROL_PLAY_PAUSE -> {
                                val currentState = controller.playbackState?.state
                                val isPlaying = currentState == PlaybackStateCompat.STATE_PLAYING ||
                                    currentState == PlaybackStateCompat.STATE_BUFFERING
                                if (isPlaying) controls.pause() else controls.play()
                            }
                            CONTROL_PREVIOUS -> controls.skipToPrevious()
                            CONTROL_NEXT -> controls.skipToNext()
                            CONTROL_SHUFFLE -> {
                                // Some media-session implementations briefly report
                                // SHUFFLE_MODE_INVALID while reconnecting. Fall back
                                // to the last state published by Pulse instead of
                                // interpreting INVALID as an enabled state.
                                val preferences = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                                val currentMode = controller.shuffleMode.takeIf {
                                    it == PlaybackStateCompat.SHUFFLE_MODE_NONE ||
                                        it == PlaybackStateCompat.SHUFFLE_MODE_ALL
                                } ?: if (preferences.getBoolean("shuffle", false)) {
                                    PlaybackStateCompat.SHUFFLE_MODE_ALL
                                } else {
                                    PlaybackStateCompat.SHUFFLE_MODE_NONE
                                }
                                val nextMode = if (currentMode == PlaybackStateCompat.SHUFFLE_MODE_ALL) {
                                    PlaybackStateCompat.SHUFFLE_MODE_NONE
                                } else {
                                    PlaybackStateCompat.SHUFFLE_MODE_ALL
                                }
                                controls.setShuffleMode(nextMode)
                                preferences.edit()
                                    .putBoolean("shuffle", nextMode == PlaybackStateCompat.SHUFFLE_MODE_ALL)
                                    .apply()
                            }
                            CONTROL_REPEAT -> {
                                // Repeat is a three-state cycle: off -> all -> one -> off.
                                // Use Pulse's last published value if the session has
                                // not exposed a repeat mode yet.
                                val preferences = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                                val currentMode = controller.repeatMode.takeIf {
                                    it == PlaybackStateCompat.REPEAT_MODE_NONE ||
                                        it == PlaybackStateCompat.REPEAT_MODE_ALL ||
                                        it == PlaybackStateCompat.REPEAT_MODE_ONE
                                } ?: when (preferences.getInt("repeat", 0)) {
                                    1 -> PlaybackStateCompat.REPEAT_MODE_ONE
                                    2 -> PlaybackStateCompat.REPEAT_MODE_ALL
                                    else -> PlaybackStateCompat.REPEAT_MODE_NONE
                                }
                                val nextMode = when (currentMode) {
                                    PlaybackStateCompat.REPEAT_MODE_NONE -> PlaybackStateCompat.REPEAT_MODE_ALL
                                    PlaybackStateCompat.REPEAT_MODE_ALL -> PlaybackStateCompat.REPEAT_MODE_ONE
                                    else -> PlaybackStateCompat.REPEAT_MODE_NONE
                                }
                                controls.setRepeatMode(nextMode)
                                preferences.edit().putInt("repeat", when (nextMode) {
                                    PlaybackStateCompat.REPEAT_MODE_ONE -> 1
                                    PlaybackStateCompat.REPEAT_MODE_ALL -> 2
                                    else -> 0
                                }).apply()
                            }
                        }
                        updateWidgetFromController(context, controller)
                        // Keep a short-lived media-session subscription so the
                        // widget follows the restored metadata and playback state
                        // even when the Flutter activity is not running.
                        val connectionHandler = Handler(Looper.getMainLooper())
                        val disconnectWhenIdle = object : Runnable {
                            override fun run() {
                                val state = controller.playbackState?.state
                                val isActive = state == PlaybackStateCompat.STATE_PLAYING ||
                                    state == PlaybackStateCompat.STATE_BUFFERING
                                if (isActive) {
                                    // Keep the widget synchronized while the
                                    // service is playing, even with no Activity.
                                    connectionHandler.postDelayed(this, 15000L)
                                } else {
                                    try {
                                        controller.unregisterCallback(sessionCallback)
                                        browser.disconnect()
                                    } catch (error: Exception) {
                                        Log.w(TAG, "Could not close widget media connection.", error)
                                    }
                                }
                            }
                        }
                        connectionHandler.postDelayed(disconnectWhenIdle, 15000L)
                    } catch (error: Exception) {
                        Log.e(TAG, "Could not send media control: $control", error)
                        browser.disconnect()
                    } finally {
                        pendingResult.finish()
                    }
                }

                override fun onConnectionFailed() {
                    Log.w(TAG, "Could not connect to the Pulse media session.")
                    pendingResult.finish()
                }

                override fun onConnectionSuspended() {
                    browser.disconnect()
                    pendingResult.finish()
                }
            }
            browser = MediaBrowserCompat(
                context,
                ComponentName(context, "com.ryanheise.audioservice.AudioService"),
                callback,
                null,
            )
            try {
                browser.connect()
            } catch (error: Exception) {
                Log.e(TAG, "Could not connect to the Pulse media session.", error)
                browser.disconnect()
                pendingResult.finish()
            }
        }

        private val pendingRemoteArtwork = mutableSetOf<String>()

        private fun loadRemoteArtwork(context: Context, artworkUri: String) {
            synchronized(pendingRemoteArtwork) {
                if (!pendingRemoteArtwork.add(artworkUri)) return
            }
            Thread {
                try {
                    val connection = URL(artworkUri).openConnection().apply {
                        connectTimeout = 8000
                        readTimeout = 10000
                    }
                    val bitmap = connection.getInputStream().use {
                        BitmapFactory.decodeStream(it)
                    } ?: return@Thread
                    val output = context.getFileStreamPath(ARTWORK_FILE)
                    FileOutputStream(output).use {
                        bitmap.compress(Bitmap.CompressFormat.JPEG, 90, it)
                    }
                    bitmap.recycle()
                    cachedArtwork = null
                    cachedArtworkModified = 0L
                    cachedArtworkLength = 0L
                    Handler(Looper.getMainLooper()).post {
                        val preferences = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                        preferences.edit().putString("artworkUri", artworkUri).apply()
                        val manager = AppWidgetManager.getInstance(context)
                        val component = ComponentName(context, PulseMusicWidget::class.java)
                        manager.getAppWidgetIds(component).forEach {
                            updateWidget(context, manager, it)
                        }
                    }
                } catch (error: Exception) {
                    Log.w(TAG, "Could not download online widget artwork.", error)
                } finally {
                    synchronized(pendingRemoteArtwork) {
                        pendingRemoteArtwork.remove(artworkUri)
                    }
                }
            }.start()
        }

        private fun updateWidgetFromController(
            context: Context,
            controller: MediaControllerCompat,
        ) {
            val metadata = controller.metadata
            val state = controller.playbackState
            val preferences = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val editor = preferences.edit()
            metadata?.getString(MediaMetadataCompat.METADATA_KEY_TITLE)
                ?.takeIf { it.isNotBlank() }
                ?.let { editor.putString("title", it) }
            metadata?.getString(MediaMetadataCompat.METADATA_KEY_ARTIST)
                ?.takeIf { it.isNotBlank() }
                ?.let { editor.putString("artist", it) }
            metadata?.getLong(MediaMetadataCompat.METADATA_KEY_DURATION)
                ?.takeIf { it > 0L }
                ?.let { editor.putLong("duration", it) }
            val artworkUri = metadata?.getString(MediaMetadataCompat.METADATA_KEY_ART_URI)
                ?: metadata?.getString(MediaMetadataCompat.METADATA_KEY_ALBUM_ART_URI)
            if (!artworkUri.isNullOrBlank() &&
                (artworkUri != preferences.getString("artworkUri", null) ||
                    !context.getFileStreamPath(ARTWORK_FILE).exists())
            ) {
                if (artworkUri.startsWith("https://") || artworkUri.startsWith("http://")) {
                    loadRemoteArtwork(context, artworkUri)
                } else {
                    try {
                        val bitmap = context.contentResolver
                            .openInputStream(Uri.parse(artworkUri))
                            ?.use { BitmapFactory.decodeStream(it) }
                        if (bitmap != null) {
                            FileOutputStream(context.getFileStreamPath(ARTWORK_FILE)).use {
                                bitmap.compress(Bitmap.CompressFormat.JPEG, 90, it)
                            }
                            bitmap.recycle()
                            cachedArtwork = null
                            cachedArtworkModified = 0L
                            cachedArtworkLength = 0L
                            editor.putString("artworkUri", artworkUri)
                        }
                    } catch (error: Exception) {
                        Log.w(TAG, "Could not refresh widget artwork from media session.", error)
                    }
                }
            }
            if (state != null) {
                editor.putBoolean(
                    "playing",
                    state.state == PlaybackStateCompat.STATE_PLAYING ||
                        state.state == PlaybackStateCompat.STATE_BUFFERING,
                )
                editor.putLong("position", state.position.coerceAtLeast(0L))
                if (state.shuffleMode == PlaybackStateCompat.SHUFFLE_MODE_NONE ||
                    state.shuffleMode == PlaybackStateCompat.SHUFFLE_MODE_ALL
                ) {
                    editor.putBoolean(
                        "shuffle",
                        state.shuffleMode == PlaybackStateCompat.SHUFFLE_MODE_ALL,
                    )
                }
                if (state.repeatMode == PlaybackStateCompat.REPEAT_MODE_NONE ||
                    state.repeatMode == PlaybackStateCompat.REPEAT_MODE_ONE ||
                    state.repeatMode == PlaybackStateCompat.REPEAT_MODE_ALL
                ) {
                    editor.putInt(
                        "repeat",
                        when (state.repeatMode) {
                            PlaybackStateCompat.REPEAT_MODE_ONE -> 1
                            PlaybackStateCompat.REPEAT_MODE_ALL -> 2
                            else -> 0
                        },
                    )
                }
            }
            editor.apply()
            val manager = AppWidgetManager.getInstance(context)
            val component = ComponentName(context, PulseMusicWidget::class.java)
            manager.getAppWidgetIds(component).forEach {
                updateWidget(context, manager, it)
            }
        }

        private const val DEFAULT_ACCENT = 0xFFFF525D.toInt()
    }
}
