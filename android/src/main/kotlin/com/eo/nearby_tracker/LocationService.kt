package com.eo.nearby_tracker

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.location.Location
import android.location.LocationManager
import android.os.Build
import android.os.IBinder

/**
 * Foreground service (type=location) that owns background tracking:
 * [LocationEngine], [NetworkMonitor], [PowerMonitor] and [LocationUploader].
 *
 * Why a foreground service: since Android 8, background apps get only a
 * few location fixes per hour and may be killed at any time. A
 * `location`-typed foreground service is the documented way to keep
 * receiving updates, and its notification is the user-visible signal the
 * OS requires.
 *
 * Why START_STICKY: if the OS kills the process under memory pressure, it
 * restarts the service with a null intent. Every input is re-read from
 * [ConfigStore], so that restart needs nothing from Dart.
 *
 * All state is touched only on the main thread: location, network and
 * upload-error callbacks are all posted there.
 */
class LocationService : Service() {

    companion object {
        private const val CHANNEL_ID = "nearby_tracker"
        private const val NOTIFICATION_ID = 0x4E54
        private const val RECONNECT_FIX_MAX_AGE_MS = 2 * 60_000L

        /**
         * Optional host drawable used as the notification's small icon. The
         * launcher icon is a fallback, but it is often an adaptive or
         * coloured icon that renders as a blank square in the status bar.
         */
        private const val HOST_ICON_NAME = "nearby_tracker_notification_icon"

        /** True between onCreate and onDestroy. A new process starts it at false, which matches reality. */
        @Volatile
        var isRunning = false
            private set

        /**
         * Starts or refreshes the service. Calling it while running re-reads
         * the config, so configure() takes effect with no restart.
         */
        internal fun start(context: Context) {
            val intent = Intent(context, LocationService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        internal fun stop(context: Context) {
            context.stopService(Intent(context, LocationService::class.java))
        }

        private fun granted(context: Context, permission: String) =
            context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

        internal fun hasFineLocation(context: Context) =
            granted(context, Manifest.permission.ACCESS_FINE_LOCATION)

        /**
         * FINE or COARSE. On Android 12+ the user may pick "Approximate",
         * which grants only COARSE. That is enough, since NETWORK fixes are
         * coarse anyway.
         */
        internal fun hasForegroundLocation(context: Context) =
            hasFineLocation(context) || granted(context, Manifest.permission.ACCESS_COARSE_LOCATION)

        /** Before Android 10 there was no separate background permission: foreground implied it. */
        internal fun hasBackgroundLocation(context: Context) =
            hasForegroundLocation(context) &&
                (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ||
                    granted(context, Manifest.permission.ACCESS_BACKGROUND_LOCATION))
    }

    private lateinit var store: ConfigStore
    private lateinit var lm: LocationManager
    private lateinit var engine: LocationEngine
    private lateinit var network: NetworkMonitor
    private lateinit var uploader: LocationUploader

    /** The single post-reconnect fix, if one is in flight. Guarded so a flapping network cannot pile requests up. */
    private var reconnectFix: OneShotLocator? = null

    private lateinit var power: PowerMonitor

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        isRunning = true
        store = ConfigStore(this)
        lm = getSystemService(LocationManager::class.java)
        uploader = LocationUploader(store) { err -> NearbyTrackerPlugin.errorSink?.success(err) }
        engine = LocationEngine(lm, { hasFineLocation(this) }) { handleFix(it, bypass = false) }
        network = NetworkMonitor(this, ::onNetworkChange)
        power = PowerMonitor(this) { onPowerSaveChange() }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val config = store.config
        // After startForegroundService() the OS requires startForeground()
        // within seconds, even if the service is about to stop, or it
        // crashes the app. So promote first and validate second.
        if (!promoteToForeground(config)) {
            stopSelf()
            return START_NOT_STICKY
        }
        if (!store.optIn || config == null || !hasBackgroundLocation(this)) {
            stopSelf()
            return START_NOT_STICKY
        }
        power.start() // Idempotent.
        network.start() // Idempotent. Its first "online" callback starts the engine.
        if (network.isOnline) {
            // Already running: reapply, because configure() may have
            // changed the interval or distance.
            engine.stop()
            startEngine(config)
        }
        return START_STICKY
    }

    override fun onDestroy() {
        isRunning = false
        reconnectFix?.cancel()
        reconnectFix = null
        engine.stop()
        network.stop()
        power.stop()
        uploader.shutdown()
        super.onDestroy()
    }

    // region Core algorithm (CLAUDE.md §4)

    /**
     * How often the OS may compute a fix (no longer an upload interval: uploads
     * are distance-only). Doubled under battery saver because the user asked
     * apps to do less.
     */
    private fun effectiveIntervalMs(config: StoredConfig) =
        config.minIntervalMinutes * 60_000L * (if (power.isPowerSave) 2 else 1)

    /**
     * minTime follows the effective interval, so battery saver also halves
     * how often the OS wakes to compute fixes, not just how often they are
     * uploaded.
     */
    private fun startEngine(config: StoredConfig) {
        engine.start(
            minTimeMs = effectiveIntervalMs(config) / 2,
            minDistanceM = config.distanceFilterMeters.toFloat(),
        )
    }

    /** Re-subscribe with the new minTime. Offline the engine is paused anyway; it picks up the new value on reconnect. */
    private fun onPowerSaveChange() {
        val config = store.config ?: return
        if (!network.isOnline) return
        engine.stop()
        startEngine(config)
    }

    /**
     * Online: resume updates and take one fresh fix that skips the throttle,
     * so the server learns the current position right after a gap.
     * Offline: pause updates completely, since there is no point waking
     * radios for fixes that would be dropped.
     */
    private fun onNetworkChange(online: Boolean) {
        val config = store.config ?: return
        if (online) {
            startEngine(config)
            requestReconnectFix()
        } else {
            engine.stop()
            reconnectFix?.cancel()
            reconnectFix = null
        }
    }

    private fun requestReconnectFix() {
        if (reconnectFix != null) return
        val locator = OneShotLocator(
            context = this,
            lm = lm,
            hasFine = hasFineLocation(this),
            useGps = false, // Battery first: this runs in the background.
            lastKnownMaxAgeMs = RECONNECT_FIX_MAX_AGE_MS,
        )
        reconnectFix = locator
        locator.start { loc ->
            reconnectFix = null
            if (loc != null) handleFix(loc, bypass = true)
        }
    }

    private fun handleFix(loc: Location, bypass: Boolean) {
        if (!store.optIn || !network.isOnline) return // No backlog: offline fixes are dropped.
        if (Throttle.isJunk(loc)) return
        val config = store.config ?: return
        val now = System.currentTimeMillis()
        if (Throttle.shouldUpload(loc, store.lastUpload, config.distanceFilterMeters, bypass)) {
            uploader.upload(loc, AppState.current())
            // Saved whether or not the upload succeeds. With no retries,
            // a failure just waits for the next qualifying fix.
            store.saveLastUpload(loc.latitude, loc.longitude, now)
        }
        NearbyTrackerPlugin.locationSink?.success(loc.toTrackerMap())
    }

    // endregion

    // region Notification

    private fun promoteToForeground(config: StoredConfig?): Boolean = try {
        val notification = buildNotification(
            title = config?.notificationTitle ?: "Nearby is active",
            text = config?.notificationText ?: "Sharing your approximate location",
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        true
    } catch (_: SecurityException) {
        false // Android 14+: location permission was revoked.
    } catch (_: IllegalStateException) {
        false // Android 12+: ForegroundServiceStartNotAllowedException.
    }

    private fun buildNotification(title: String, text: String): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            // IMPORTANCE_MIN keeps the notification collapsed, with no status
            // bar icon on most devices, while still meeting the
            // foreground-service requirement.
            val channel = NotificationChannel(CHANNEL_ID, "Location sharing", NotificationManager.IMPORTANCE_MIN)
                .apply { setShowBadge(false) }
            getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this).setPriority(Notification.PRIORITY_MIN)
        }
        val launch = packageManager.getLaunchIntentForPackage(packageName)?.let {
            PendingIntent.getActivity(
                this, 0, it,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        }
        @Suppress("DiscouragedApi") // A lookup by name lets hosts supply an icon with no config API.
        val hostIcon = resources.getIdentifier(HOST_ICON_NAME, "drawable", packageName)
        return builder
            .setContentTitle(title)
            .setContentText(text)
            .setSmallIcon(if (hostIcon != 0) hostIcon else applicationInfo.icon)
            .setOngoing(true)
            .setShowWhen(false)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setContentIntent(launch)
            .build()
    }

    // endregion
}
