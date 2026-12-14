package com.eo.nearby_tracker

import android.content.Context
import android.content.SharedPreferences
import org.json.JSONObject

/** Native copy of Dart's TrackerConfig. */
internal data class StoredConfig(
    val uploadUrl: String,
    val distanceFilterMeters: Int,
    val minIntervalMinutes: Int,
    val notificationTitle: String,
    val notificationText: String,
) {
    companion object {
        /**
         * Parses the `configure` arguments (`TrackerConfig.toMap()`).
         * Returns null when they are invalid.
         */
        fun fromArgs(args: Map<*, *>): StoredConfig? {
            val url = args["uploadUrl"] as? String ?: return null
            // Dart checks this too. This copy guards hosts that skip the facade.
            if (!url.startsWith("https://", ignoreCase = true)) return null
            val distance = (args["distanceFilterMeters"] as? Number)?.toInt() ?: 300
            val interval = (args["minIntervalMinutes"] as? Number)?.toInt() ?: 15
            if (distance <= 0 || interval <= 0) return null
            return StoredConfig(
                uploadUrl = url,
                distanceFilterMeters = distance,
                minIntervalMinutes = interval,
                notificationTitle = args["notificationTitle"] as? String ?: "Nearby is active",
                notificationText = args["notificationText"] as? String
                    ?: "Sharing your approximate location",
            )
        }
    }
}

/**
 * Persistent plugin state in a private SharedPreferences file.
 *
 * Everything the service needs lives here rather than in memory, because the
 * service can be restarted by the OS (START_STICKY) or by BootReceiver with
 * no Flutter engine and no Dart call that could hand it the config again.
 *
 * Headers, which may hold a bearer token, are kept here as well. The file is
 * private to the app's sandbox. Encrypting it would need androidx.security,
 * a dependency the zero-dependency rule forbids.
 */
internal class ConfigStore(context: Context) {
    private val prefs: SharedPreferences =
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    /**
     * Set after a location request is denied while
     * `shouldShowRequestPermissionRationale` is false.
     *
     * Android has no API for "permanently denied". Before the first request
     * the rationale is also false, so a remembered "we already asked" flag is
     * the only way to tell "never asked" apart from "denied, don't ask again".
     */
    var locationPermanentlyDenied: Boolean
        get() = prefs.getBoolean(KEY_PERM_DENIED, false)
        set(value) = prefs.edit().putBoolean(KEY_PERM_DENIED, value).apply()

    /** The user opted in with `start()` and has not called `stop()`. Survives reboots. */
    var optIn: Boolean
        get() = prefs.getBoolean(KEY_OPT_IN, false)
        set(value) = prefs.edit().putBoolean(KEY_OPT_IN, value).apply()

    var config: StoredConfig?
        get() {
            val url = prefs.getString(KEY_URL, null) ?: return null
            return StoredConfig(
                uploadUrl = url,
                distanceFilterMeters = prefs.getInt(KEY_DISTANCE, 300),
                minIntervalMinutes = prefs.getInt(KEY_INTERVAL, 15),
                notificationTitle = prefs.getString(KEY_NOTIF_TITLE, null) ?: "Nearby is active",
                notificationText = prefs.getString(KEY_NOTIF_TEXT, null)
                    ?: "Sharing your approximate location",
            )
        }
        set(value) {
            val e = prefs.edit()
            if (value == null) {
                listOf(KEY_URL, KEY_DISTANCE, KEY_INTERVAL, KEY_NOTIF_TITLE, KEY_NOTIF_TEXT).forEach(e::remove)
            } else {
                e.putString(KEY_URL, value.uploadUrl)
                    .putInt(KEY_DISTANCE, value.distanceFilterMeters)
                    .putInt(KEY_INTERVAL, value.minIntervalMinutes)
                    .putString(KEY_NOTIF_TITLE, value.notificationTitle)
                    .putString(KEY_NOTIF_TEXT, value.notificationText)
            }
            e.apply()
        }

    /**
     * Upload headers. They are stored apart from [config] so that
     * `updateHeaders` (token refresh) can replace them without touching
     * anything else. The uploader reads them for every request, so a new
     * token applies from the next upload.
     */
    var headers: Map<String, String>
        get() {
            val raw = prefs.getString(KEY_HEADERS, null) ?: return emptyMap()
            return runCatching {
                val json = JSONObject(raw)
                json.keys().asSequence().associateWith { json.getString(it) }
            }.getOrDefault(emptyMap())
        }
        set(value) = prefs.edit().putString(KEY_HEADERS, JSONObject(value).toString()).apply()

    /** Last uploaded fix and when it was sent (wall-clock ms), so the throttle survives process death. */
    val lastUpload: LastUpload?
        get() {
            if (!prefs.contains(KEY_LAST_AT)) return null
            return LastUpload(
                lat = Double.fromBits(prefs.getLong(KEY_LAST_LAT, 0)),
                lng = Double.fromBits(prefs.getLong(KEY_LAST_LNG, 0)),
                atMillis = prefs.getLong(KEY_LAST_AT, 0),
            )
        }

    fun saveLastUpload(lat: Double, lng: Double, atMillis: Long) {
        prefs.edit()
            .putLong(KEY_LAST_LAT, lat.toRawBits())
            .putLong(KEY_LAST_LNG, lng.toRawBits())
            .putLong(KEY_LAST_AT, atMillis)
            .apply()
    }

    /**
     * Called on `stop()`. Opting out should leave no location on disk, and
     * the next `start()` should upload immediately instead of waiting out an
     * old throttle window.
     */
    fun clearLastUpload() {
        prefs.edit().remove(KEY_LAST_LAT).remove(KEY_LAST_LNG).remove(KEY_LAST_AT).apply()
    }

    private companion object {
        const val PREFS_NAME = "com.eo.nearby_tracker"
        const val KEY_PERM_DENIED = "location_permanently_denied"
        const val KEY_OPT_IN = "opt_in"
        const val KEY_URL = "upload_url"
        const val KEY_DISTANCE = "distance_filter_m"
        const val KEY_INTERVAL = "min_interval_min"
        const val KEY_NOTIF_TITLE = "notification_title"
        const val KEY_NOTIF_TEXT = "notification_text"
        const val KEY_HEADERS = "headers"
        const val KEY_LAST_LAT = "last_lat"
        const val KEY_LAST_LNG = "last_lng"
        const val KEY_LAST_AT = "last_upload_at"
    }
}

internal data class LastUpload(val lat: Double, val lng: Double, val atMillis: Long)
