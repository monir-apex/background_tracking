package com.eo.nearby_tracker

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.PowerManager

/**
 * Tracks battery saver and calls [onChange] when it toggles.
 *
 * When the user turns battery saver on, they are asking apps to do less, so
 * the upload interval doubles (CLAUDE.md §4).
 *
 * The receiver is registered at runtime because Android 8+ no longer
 * delivers ACTION_POWER_SAVE_MODE_CHANGED to manifest receivers. It lives
 * exactly as long as the service.
 */
internal class PowerMonitor(
    private val context: Context,
    private val onChange: (powerSave: Boolean) -> Unit,
) {
    private val pm = context.getSystemService(PowerManager::class.java)
    private var registered = false

    /** Current state. It is read directly, so it is correct even before the first broadcast. */
    val isPowerSave: Boolean get() = pm?.isPowerSaveMode == true

    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context, intent: Intent) = onChange(isPowerSave)
    }

    fun start() {
        if (registered) return
        val filter = IntentFilter(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            // A system broadcast still reaches a non-exported receiver, and
            // other apps cannot fake it.
            context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            context.registerReceiver(receiver, filter)
        }
        registered = true
    }

    fun stop() {
        if (registered) runCatching { context.unregisterReceiver(receiver) }
        registered = false
    }
}
