package com.eo.nearby_tracker

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Restarts tracking after a reboot or an app update.
 *
 * Both events kill the foreground service, and START_STICKY does not
 * survive either one. Without this receiver an opted-in user would silently
 * stop sharing until they next opened the app.
 *
 * It restarts only if the user is still opted in, a config exists, and
 * background permission is still granted, because the user may have revoked
 * it in Settings in the meantime. Starting without it would crash on
 * Android 14+ and would be wrong anyway.
 *
 * BOOT_COMPLETED is one of the broadcasts exempt from Android 12's ban on
 * starting foreground services from the background, and Android 15 does not
 * restrict `location`-type services from it.
 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_MY_PACKAGE_REPLACED -> Unit
            else -> return // Ignore anything unexpected.
        }
        val store = ConfigStore(context)
        if (!store.optIn || store.config == null) return
        if (!LocationService.hasBackgroundLocation(context)) return
        try {
            LocationService.start(context)
        } catch (_: RuntimeException) {
            // ForegroundServiceStartNotAllowedException on unusual OEM
            // builds. Tracking resumes the next time the app calls start().
        }
    }
}
