package com.eo.nearby_tracker

import android.app.ActivityManager

/**
 * What the host app's UI is doing when a location is uploaded, sent as
 * `app_state` so the backend can tell foreground, background and killed
 * uploads apart:
 *
 * - "foreground": an activity is attached and visible (process importance
 *   is IMPORTANCE_FOREGROUND; a foreground *service* alone only reaches
 *   IMPORTANCE_FOREGROUND_SERVICE, so the notification doesn't count).
 * - "background": an activity still exists but is not visible (Home pressed,
 *   another app opened, screen off).
 * - "killed": no activity at all. The UI was swiped away or the OS destroyed
 *   it, or the process was started without UI (boot, app update, START_STICKY
 *   restart), and only [LocationService] is running.
 *
 * The count comes from the plugin's ActivityAware callbacks, so it covers
 * every engine that attaches an activity. It's process-wide because the
 * service and the plugin share the process.
 */
internal object AppState {
    // Plain synchronized Int: AtomicInteger.updateAndGet needs API 24 (minSdk is 23).
    private var attachedActivities = 0

    @Synchronized fun activityAttached() {
        attachedActivities++
    }

    @Synchronized fun activityDetached() {
        if (attachedActivities > 0) attachedActivities--
    }

    fun current(): String {
        if (synchronized(this) { attachedActivities } == 0) return "killed"
        val info = ActivityManager.RunningAppProcessInfo()
        ActivityManager.getMyMemoryState(info)
        return if (info.importance <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND) {
            "foreground"
        } else {
            "background"
        }
    }
}
