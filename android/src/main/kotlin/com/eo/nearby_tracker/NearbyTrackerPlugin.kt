package com.eo.nearby_tracker

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.LocationManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import io.flutter.plugin.common.PluginRegistry

/**
 * Flutter entry point on Android.
 *
 * This class bridges channels and handles permission requests, which need an
 * Activity. Tracking itself runs in `LocationService`, which works without an
 * engine, so killing the Flutter UI never stops uploads.
 *
 * `configure`/`updateHeaders` only persist to [ConfigStore].
 * `start`/`stop` persist the opt-in flag and start or stop [LocationService].
 * Persisting first is what lets the service, BootReceiver and START_STICKY
 * restarts work with no Dart running.
 */
class NearbyTrackerPlugin :
    FlutterPlugin,
    MethodCallHandler,
    ActivityAware,
    PluginRegistry.RequestPermissionsResultListener {

    private lateinit var context: Context
    private lateinit var store: ConfigStore
    private lateinit var methodChannel: MethodChannel
    private lateinit var locationChannel: EventChannel
    private lateinit var errorChannel: EventChannel

    private var activityBinding: ActivityPluginBinding? = null
    private val activity: Activity? get() = activityBinding?.activity

    /** The in-flight `requestPermission` call. Only one dialog can be on screen at a time. */
    private var pendingPermissionResult: Result? = null
    private var pendingStage: Stage? = null

    /** One-shot fixes still running, so they can be cancelled on detach and release the GPS. */
    private val activeOneShots = mutableSetOf<OneShotLocator>()

    /**
     * Steps of the permission flow. Android only shows one system dialog per
     * `requestPermissions` call, so the steps are chained through
     * [onRequestPermissionsResult].
     */
    private enum class Stage { FOREGROUND, BACKGROUND, NOTIFICATIONS }

    /**
     * Sinks are held statically: the service outlives any single engine and
     * forwards to whichever engine is currently listening, if one is.
     */
    companion object {
        const val METHOD_CHANNEL = "com.eo.nearby_tracker/methods"
        const val LOCATION_CHANNEL = "com.eo.nearby_tracker/locations"
        const val ERROR_CHANNEL = "com.eo.nearby_tracker/errors"

        /** Arbitrary, but unique enough not to collide with the host's own request codes. */
        private const val PERMISSION_REQUEST_CODE = 0x4E54 // "NT"

        // Wire names of TrackerPermission. They must match the Dart enum.
        private const val DENIED = "denied"
        private const val WHILE_IN_USE = "whileInUse"
        private const val ALWAYS = "always"
        private const val PERMANENTLY_DENIED = "permanentlyDenied"

        // TrackerException codes.
        private const val NO_PERMISSION = "NO_PERMISSION"
        private const val LOCATION_DISABLED = "LOCATION_DISABLED"
        private const val NOT_CONFIGURED = "NOT_CONFIGURED"
        private const val INVALID_CONFIG = "INVALID_CONFIG"
        private const val START_FAILED = "START_FAILED"

        @Volatile
        var locationSink: EventChannel.EventSink? = null
            internal set

        @Volatile
        var errorSink: EventChannel.EventSink? = null
            internal set
    }

    // region FlutterPlugin

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        store = ConfigStore(context)
        val messenger = binding.binaryMessenger
        methodChannel = MethodChannel(messenger, METHOD_CHANNEL).also {
            it.setMethodCallHandler(this)
        }
        locationChannel = EventChannel(messenger, LOCATION_CHANNEL).also {
            it.setStreamHandler(SinkHandler { locationSink = it })
        }
        errorChannel = EventChannel(messenger, ERROR_CHANNEL).also {
            it.setStreamHandler(SinkHandler { errorSink = it })
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel.setMethodCallHandler(null)
        locationChannel.setStreamHandler(null)
        errorChannel.setStreamHandler(null)
        // Drop the sinks so the service does not post to a dead engine.
        locationSink = null
        errorSink = null
        activeOneShots.forEach { it.cancel() }
        activeOneShots.clear()
    }

    // endregion

    // region ActivityAware

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        if (activityBinding == null) AppState.activityAttached()
        activityBinding = binding
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() = detachActivity(configChange = true)

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)

    override fun onDetachedFromActivity() = detachActivity(configChange = false)

    private fun detachActivity(configChange: Boolean) {
        if (activityBinding != null) AppState.activityDetached()
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
        // On a rotation the dialog result is delivered to the recreated
        // activity, so keep waiting. On a real detach it never arrives, so
        // answer with the current state instead of leaving the Dart Future
        // hanging.
        if (!configChange) {
            pendingPermissionResult?.success(permissionStatus())
            pendingPermissionResult = null
            pendingStage = null
        }
    }

    // endregion

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "permissionStatus" -> result.success(permissionStatus())
            "requestPermission" -> requestPermission(result)
            "openAppSettings" -> {
                openAppSettings()
                result.success(null)
            }
            "openBatteryOptimizationSettings" -> {
                openBatteryOptimizationSettings()
                result.success(null)
            }
            "getCurrentLocation" -> getCurrentLocation(result)
            "configure" -> configure(call, result)
            "updateHeaders" -> {
                store.headers = headersFrom(call.argument<Map<*, *>>("headers"))
                result.success(null)
            }
            "start" -> start(result)
            "stop" -> {
                stop()
                result.success(null)
            }
            "isRunning" -> result.success(store.optIn && LocationService.isRunning)
            else -> result.notImplemented()
        }
    }

    // region Lifecycle

    private fun headersFrom(raw: Map<*, *>?): Map<String, String> =
        raw.orEmpty().entries
            .mapNotNull { (k, v) -> if (k is String && v is String) k to v else null }
            .toMap()

    private fun configure(call: MethodCall, result: Result) {
        val args = call.arguments as? Map<*, *>
        val config = args?.let { StoredConfig.fromArgs(it) }
        if (config == null) {
            result.error(INVALID_CONFIG, "uploadUrl must be https; distance and interval must be > 0", null)
            return
        }
        store.config = config
        store.headers = headersFrom(args["headers"] as? Map<*, *>)
        // Running already: refresh, so new intervals and notification text apply now.
        if (store.optIn && LocationService.isRunning) {
            runCatching { LocationService.start(context) }
        }
        result.success(null)
    }

    /**
     * Fails fast in the foreground, where the host can show UI, rather than
     * letting the service quietly stop itself later.
     */
    private fun start(result: Result) {
        if (store.config == null) {
            result.error(NOT_CONFIGURED, "Call configure() before start()", null)
            return
        }
        if (!LocationService.hasBackgroundLocation(context)) {
            result.error(NO_PERMISSION, "Background (\"Allow all the time\") location permission required", null)
            return
        }
        store.optIn = true
        try {
            LocationService.start(context)
        } catch (e: RuntimeException) {
            // Android 12+ refuses to start a foreground service from the
            // background. Roll the opt-in back so state stays truthful.
            store.optIn = false
            result.error(START_FAILED, e.message ?: e.javaClass.simpleName, null)
            return
        }
        result.success(null)
    }

    /** Opt out: clear the flag first so a racing restart (boot or START_STICKY) sees it and exits. */
    private fun stop() {
        store.optIn = false
        store.clearLastUpload()
        LocationService.stop(context)
    }

    // endregion

    // region Permissions

    private fun hasForegroundLocation() = LocationService.hasForegroundLocation(context)

    private fun hasBackgroundLocation() = LocationService.hasBackgroundLocation(context)

    private fun hasNotifications() =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED

    private fun rationaleSuppressed(act: Activity) =
        !act.shouldShowRequestPermissionRationale(Manifest.permission.ACCESS_FINE_LOCATION) &&
            !act.shouldShowRequestPermissionRationale(Manifest.permission.ACCESS_COARSE_LOCATION)

    /** Maps the current grants to a TrackerPermission name. It never prompts. */
    private fun permissionStatus(): String {
        if (hasForegroundLocation()) {
            // Granted in Settings since the last denial, so forget that denial.
            store.locationPermanentlyDenied = false
            return if (hasBackgroundLocation()) ALWAYS else WHILE_IN_USE
        }
        // Without an Activity the rationale cannot be checked, so trust the
        // flag. With one, re-check it: the user may have reset permissions in
        // Settings, which makes the dialog appear again.
        val act = activity
        val permanent = store.locationPermanentlyDenied && (act == null || rationaleSuppressed(act))
        return if (permanent) PERMANENTLY_DENIED else DENIED
    }

    private fun requestPermission(result: Result) {
        if (pendingPermissionResult != null) {
            result.error("REQUEST_IN_PROGRESS", "A permission request is already showing", null)
            return
        }
        val act = activity
        if (act == null) {
            // No UI to show a dialog on, for example when called from a
            // background isolate. Report the state instead of failing.
            result.success(permissionStatus())
            return
        }
        continuePermissionFlow(act, result, after = null)
    }

    /**
     * Decides the next dialog, or answers [result] when the flow is complete.
     *
     * - Without foreground permission, ask for FINE + COARSE, plus
     *   POST_NOTIFICATIONS on Android 13+ so the foreground-service
     *   notification is visible.
     * - On Android 10 only, the background permission may be requested
     *   in-app, so it is.
     * - On Android 11+ the system refuses to show a background dialog and
     *   only offers it in Settings, so the flow stops at `whileInUse` and the
     *   host calls `openAppSettings()`.
     * - If foreground was already granted, the notification permission can
     *   still be asked for on its own.
     */
    private fun continuePermissionFlow(act: Activity, result: Result, after: Stage?) {
        val fg = hasForegroundLocation()
        when {
            after == null && !fg -> {
                val perms = mutableListOf(
                    Manifest.permission.ACCESS_FINE_LOCATION,
                    Manifest.permission.ACCESS_COARSE_LOCATION,
                )
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    perms += Manifest.permission.POST_NOTIFICATIONS
                }
                ask(act, result, Stage.FOREGROUND, perms)
            }

            fg && Build.VERSION.SDK_INT == Build.VERSION_CODES.Q &&
                !hasBackgroundLocation() && after != Stage.BACKGROUND ->
                ask(act, result, Stage.BACKGROUND, listOf(Manifest.permission.ACCESS_BACKGROUND_LOCATION))

            fg && after == null && !hasNotifications() ->
                ask(act, result, Stage.NOTIFICATIONS, listOf(Manifest.permission.POST_NOTIFICATIONS))

            else -> result.success(permissionStatus())
        }
    }

    private fun ask(act: Activity, result: Result, stage: Stage, perms: List<String>) {
        pendingPermissionResult = result
        pendingStage = stage
        act.requestPermissions(perms.toTypedArray(), PERMISSION_REQUEST_CODE)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != PERMISSION_REQUEST_CODE) return false
        val result = pendingPermissionResult ?: return true
        val stage = pendingStage
        pendingPermissionResult = null
        pendingStage = null

        val act = activity
        if (stage == Stage.FOREGROUND && act != null) {
            // Denied, and Android will not show the dialog again: remember
            // that, since the rationale API alone cannot tell this apart
            // from "never asked". An empty result means the dialog was
            // interrupted, which is not a user decision.
            if (grantResults.isNotEmpty() && !hasForegroundLocation()) {
                store.locationPermanentlyDenied = rationaleSuppressed(act)
            }
        }
        if (act == null) {
            result.success(permissionStatus())
        } else {
            continuePermissionFlow(act, result, after = stage)
        }
        return true
    }

    // endregion

    // region Settings intents

    private fun appSettingsIntent() =
        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null))

    /** Starts the first intent the device can handle. Some OEM builds remove standard settings screens. */
    private fun launchFirst(vararg intents: Intent) {
        val act = activity
        for (intent in intents) {
            try {
                if (act != null) {
                    act.startActivity(intent)
                } else {
                    context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                }
                return
            } catch (_: ActivityNotFoundException) {
                // Try the next one.
            } catch (_: SecurityException) {
                // Some OEMs protect these screens.
            }
        }
    }

    private fun openAppSettings() = launchFirst(appSettingsIntent())

    /**
     * If the app is not exempt yet, show the system "Allow app to run in
     * background?" dialog (ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS). That
     * is one tap for the user, instead of searching a list. Otherwise, or if
     * the dialog is unavailable, fall back to the full optimisation list and
     * then to the app's settings page.
     *
     * Google Play restricts REQUEST_IGNORE_BATTERY_OPTIMIZATIONS to apps
     * whose core function needs it. Hosts either justify it in the Play
     * Console or remove it with `tools:node="remove"`, in which case this
     * opens the list screen instead (see README).
     */
    @Suppress("BatteryLife")
    private fun openBatteryOptimizationSettings() {
        val pm = context.getSystemService(PowerManager::class.java)
        val pkg = context.packageName
        val intents = buildList {
            // Without the permission the dialog closes silently instead of
            // throwing, so the fallbacks below would never run. Hosts may
            // remove the permission from their manifest (see README), so
            // check it first.
            val canAskDirectly = context.checkSelfPermission(
                Manifest.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
            ) == PackageManager.PERMISSION_GRANTED
            if (canAskDirectly && pm?.isIgnoringBatteryOptimizations(pkg) == false) {
                add(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$pkg")))
            }
            add(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
            add(appSettingsIntent())
        }
        launchFirst(*intents.toTypedArray())
    }

    // endregion

    // region One-shot location

    private fun getCurrentLocation(result: Result) {
        if (!hasForegroundLocation()) {
            result.error(NO_PERMISSION, "Location permission not granted", null)
            return
        }
        val lm = context.getSystemService(LocationManager::class.java)
        if (lm == null || !lm.isLocationOn()) {
            result.error(LOCATION_DISABLED, "Location services are turned off", null)
            return
        }
        val locator = OneShotLocator(
            context = context,
            lm = lm,
            hasFine = LocationService.hasFineLocation(context),
        )
        activeOneShots += locator
        locator.start { loc ->
            activeOneShots -= locator
            result.success(loc?.toTrackerMap())
        }
    }

    // endregion

    /** Hands the sink to [assign] on listen and clears it on cancel. */
    private class SinkHandler(
        private val assign: (EventChannel.EventSink?) -> Unit,
    ) : EventChannel.StreamHandler {
        override fun onListen(arguments: Any?, events: EventChannel.EventSink?) = assign(events)
        override fun onCancel(arguments: Any?) = assign(null)
    }
}
