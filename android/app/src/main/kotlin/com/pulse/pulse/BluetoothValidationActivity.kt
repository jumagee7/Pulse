package com.pulse.pulse

import android.app.Activity
import android.os.Bundle

/**
 * Lightweight validation endpoint used by Android 16+ Bluetooth AVRCP
 * browsing for apps backed by the legacy MediaBrowserService API.
 * It intentionally displays no UI; the actual catalogue and playback
 * controls are provided by audio_service's MediaBrowserService.
 */
class BluetoothValidationActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        finish()
    }
}
