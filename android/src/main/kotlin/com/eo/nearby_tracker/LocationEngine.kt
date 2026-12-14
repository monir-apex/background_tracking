package com.eo.nearby_tracker

import android.annotation.SuppressLint
import android.content.Context
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper

/*
 * LocationManager helpers. This uses the plain framework API, not Google
 * Play Services, so the plugin works on de-Googled devices and adds no
 * dependency.
 *
 * - [LocationEngine]: continuous, low-power updates for the background service.
 * - [Throttle]: the upload decision from CLAUDE.md §4.
 * - [OneShotLocator]: a single fix, for getCurrentLocation() and for the fresh
 *   fix taken when the network comes back.
 */

/** Value sent when a fix has no accuracy. It is above the 1000 m junk filter, so such a fix is never uploaded. */
internal const val UNKNOWN_ACCURACY = 10_000.0

/** Wire format shared by `getCurrentLocation` and the locations EventChannel. */
internal fun Location.toTrackerMap(): Map<String, Any> = mapOf(
    "lat" to latitude,
    "lng" to longitude,
    "accuracy" to if (hasAccuracy()) accuracy.toDouble() else UNKNOWN_ACCURACY,
    // Location.time is UTC epoch millis. Dart builds a UTC DateTime from it.
    "timestamp" to time,
)

/** Whether the user's master location switch is on. */
internal fun LocationManager.isLocationOn(): Boolean =
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
        isLocationEnabled
    } else {
        isProviderEnabled(LocationManager.GPS_PROVIDER) ||
            isProviderEnabled(LocationManager.NETWORK_PROVIDER)
    }

/**
 * Freshest cached fix from any provider the app may use. This is free, as
 * it never turns on a radio.
 */
@SuppressLint("MissingPermission") // Callers check permission; SecurityException is caught too.
internal fun LocationManager.freshestLastKnown(hasFine: Boolean, maxAgeMs: Long? = null): Location? {
    val providers = buildList {
        if (hasFine) add(LocationManager.GPS_PROVIDER)
        add(LocationManager.NETWORK_PROVIDER)
        // PASSIVE needs FINE before Android 12.
        if (hasFine || Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            add(LocationManager.PASSIVE_PROVIDER)
        }
    }
    return providers
        .mapNotNull { p -> runCatching { getLastKnownLocation(p) }.getOrNull() }
        .maxByOrNull { it.time }
        ?.takeIf { maxAgeMs == null || System.currentTimeMillis() - it.time <= maxAgeMs }
}

/**
 * One high-accuracy fix for `getCurrentLocation()`, with a hard [timeoutMs].
 *
 * GPS is the primary provider when FINE is granted and GPS is on. NETWORK
 * runs at the same time as a backup, because indoors GPS may never lock
 * within 15 s while a 30–100 m network fix arrives in about a second.
 * - A fix from the primary provider finishes the request at once.
 * - A secondary fix is kept as the best candidate.
 * - At timeout the result is the best candidate, else the freshest
 *   last-known fix, else `null`.
 *
 * GPS runs only for these few seconds and only on explicit request, which
 * respects the battery-first rule.
 *
 * All callbacks run on the main looper, so the state needs no locking.
 */
internal class OneShotLocator(
    private val context: Context,
    private val lm: LocationManager,
    private val hasFine: Boolean,
    /**
     * False for the reconnect fix in the background service. Battery-first
     * means GPS is used only for the explicit foreground one-shot.
     */
    private val useGps: Boolean = hasFine,
    private val timeoutMs: Long = 15_000L,
    /** If set, a cached fallback older than this is ignored and `null` is returned instead. */
    private val lastKnownMaxAgeMs: Long? = null,
) {
    private val handler = Handler(Looper.getMainLooper())
    private val cancellers = mutableListOf<() -> Unit>()
    private var onDone: ((Location?) -> Unit)? = null
    private var primary: String? = null
    private var best: Location? = null
    private val timeout = Runnable { finish(best ?: lm.freshestLastKnown(hasFine, lastKnownMaxAgeMs)) }

    /** Starts the request. [callback] is called exactly once, on the main thread. */
    fun start(callback: (Location?) -> Unit) {
        onDone = callback
        val providers = buildList {
            if (useGps && hasFine && lm.isProviderEnabled(LocationManager.GPS_PROVIDER)) {
                add(LocationManager.GPS_PROVIDER)
            }
            if (lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)) {
                add(LocationManager.NETWORK_PROVIDER)
            }
        }
        val started = providers.filter { request(it) }
        if (started.isEmpty()) {
            finish(lm.freshestLastKnown(hasFine, lastKnownMaxAgeMs))
            return
        }
        primary = started.first()
        handler.postDelayed(timeout, timeoutMs)
    }

    /** Stops any radios still active without calling the callback, for example when the engine detaches. */
    fun cancel() {
        onDone = null
        release()
    }

    @SuppressLint("MissingPermission") // Checked by the caller; SecurityException is caught below.
    private fun request(provider: String): Boolean = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val signal = CancellationSignal()
            lm.getCurrentLocation(provider, signal, context.mainExecutor) { onFix(provider, it) }
            cancellers += { signal.cancel() }
        } else {
            val listener = SingleListener { onFix(provider, it) }
            @Suppress("DEPRECATION")
            lm.requestSingleUpdate(provider, listener, Looper.getMainLooper())
            cancellers += { lm.removeUpdates(listener) }
        }
        true
    } catch (_: SecurityException) {
        false
    } catch (_: IllegalArgumentException) {
        false // The provider does not exist on this device.
    }

    private fun onFix(provider: String, loc: Location?) {
        if (onDone == null) return
        when {
            // Android 11+ returns null when the provider gives up.
            loc == null -> if (provider == primary) finish(best ?: lm.freshestLastKnown(hasFine, lastKnownMaxAgeMs))
            provider == primary -> finish(loc)
            best == null || loc.accuracy < best!!.accuracy -> best = loc
        }
    }

    private fun finish(loc: Location?) {
        val cb = onDone ?: return
        onDone = null
        release()
        cb(loc)
    }

    private fun release() {
        handler.removeCallbacks(timeout)
        cancellers.forEach { runCatching(it) }
        cancellers.clear()
    }
}

/**
 * Implements every LocationListener method explicitly. Before API 30 the
 * framework interface has no default methods, so a missing
 * `onStatusChanged`/`onProviderEnabled`/`onProviderDisabled` would crash
 * older devices with AbstractMethodError.
 */
internal class SingleListener(private val onFix: (Location) -> Unit) : LocationListener {
    override fun onLocationChanged(location: Location) = onFix(location)

    @Deprecated("Required on API < 29")
    override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) = Unit
    override fun onProviderEnabled(provider: String) = Unit
    override fun onProviderDisabled(provider: String) = Unit
}

/**
 * The upload decision from CLAUDE.md §4. It is a pure function, so the rule
 * lives in one place and is easy to reason about.
 */
internal object Throttle {
    /** Network fixes worse than this (a cell-tower guess from far away) are noise and would cause false "moved" uploads. */
    const val MAX_ACCURACY_M = 1000.0

    fun isJunk(loc: Location) = !loc.hasAccuracy() || loc.accuracy > MAX_ACCURACY_M

    /**
     * Upload only when the device moved at least [distanceFilterM] since the
     * last upload. There is deliberately no time-based heartbeat: a phone
     * that is not moving sends nothing (product decision, 2026-12-14).
     * [bypass] covers the one fix after start() / reconnect, so the server
     * still learns the current position after a gap.
     */
    fun shouldUpload(
        loc: Location,
        last: LastUpload?,
        distanceFilterM: Int,
        bypass: Boolean,
    ): Boolean {
        if (bypass || last == null) return true
        val dist = FloatArray(1)
        Location.distanceBetween(last.lat, last.lng, loc.latitude, loc.longitude, dist)
        return dist[0] >= distanceFilterM
    }
}

/**
 * Continuous background updates from LocationManager.
 *
 * Provider choice, in order of battery cost:
 * - NETWORK: Wi-Fi and cell positioning, about 30–100 m, nearly free. This
 *   is the primary provider.
 * - PASSIVE: always added. It receives fixes that other apps already paid
 *   for, at no cost to this app.
 * - GPS: only when the NETWORK provider is switched off, since there is no
 *   other way to get a fix then. Even so, OS batching at minTime / minDistance
 *   keeps the GPS mostly asleep.
 *
 * `minTimeMs` is half the upload interval, so a heartbeat upload never waits
 * almost two full intervals for the next fix. `minDistanceM` equals the
 * distance filter, so the OS drops fixes that could not trigger an upload
 * anyway.
 *
 * When providers are toggled in system settings the selection is
 * re-evaluated, so a user who turns location back on resumes tracking with
 * no restart.
 */
internal class LocationEngine(
    private val lm: LocationManager,
    private val hasFine: () -> Boolean,
    private val onFix: (Location) -> Unit,
) {
    private val listener = object : LocationListener {
        override fun onLocationChanged(location: Location) = onFix(location)

        @Deprecated("Required on API < 29")
        override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) = Unit
        override fun onProviderEnabled(provider: String) = reselect()
        override fun onProviderDisabled(provider: String) = reselect()
    }

    private var minTimeMs = 0L
    private var minDistanceM = 0f
    private var activeProviders: List<String> = emptyList()

    val isActive get() = activeProviders.isNotEmpty()

    fun start(minTimeMs: Long, minDistanceM: Float) {
        this.minTimeMs = minTimeMs
        this.minDistanceM = minDistanceM
        subscribe(chooseProviders())
    }

    fun stop() {
        runCatching { lm.removeUpdates(listener) }
        activeProviders = emptyList()
    }

    private fun chooseProviders(): List<String> = buildList {
        val networkOn = lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
        val gpsOn = lm.isProviderEnabled(LocationManager.GPS_PROVIDER)
        when {
            networkOn -> add(LocationManager.NETWORK_PROVIDER)
            gpsOn && hasFine() -> add(LocationManager.GPS_PROVIDER)
            // Neither is on. Keep listening on NETWORK so onProviderEnabled
            // fires once the user turns location back on.
            else -> add(LocationManager.NETWORK_PROVIDER)
        }
        if (hasFine() || Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            add(LocationManager.PASSIVE_PROVIDER)
        }
    }

    private fun reselect() {
        if (!isActive) return
        val wanted = chooseProviders()
        if (wanted != activeProviders) subscribe(wanted)
    }

    @SuppressLint("MissingPermission") // The service checks permission before starting the engine.
    private fun subscribe(providers: List<String>) {
        runCatching { lm.removeUpdates(listener) }
        activeProviders = providers.filter { p ->
            try {
                lm.requestLocationUpdates(p, minTimeMs, minDistanceM, listener, Looper.getMainLooper())
                true
            } catch (_: IllegalArgumentException) {
                false // The provider does not exist on this device.
            } catch (_: SecurityException) {
                false
            }
        }
    }
}
