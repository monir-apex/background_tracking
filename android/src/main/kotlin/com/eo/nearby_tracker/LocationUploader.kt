package com.eo.nearby_tracker

import android.location.Location
import android.os.Build
import android.os.Handler
import android.os.Looper
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * POSTs one location to the configured endpoint, natively, with no Dart
 * involved, because the Flutter engine may be dead in the background.
 *
 * - Uses `HttpURLConnection`, which needs no dependency.
 * - Runs on one background thread: network I/O is not allowed on main, and
 *   a single thread keeps uploads ordered and at most one in flight.
 * - There is no retry and no queue, by design. If an upload fails, the next
 *   qualifying fix tries again, so the server never receives a backlog of
 *   stale positions.
 * - Failures are reported through [onError] on the main thread: "UNAUTHORIZED"
 *   for HTTP 401 (the host should call `updateHeaders`), "HTTP <code>" for
 *   other non-2xx responses, and "NETWORK_ERROR: ..." for I/O failures.
 */
internal class LocationUploader(
    private val store: ConfigStore,
    private val onError: (String) -> Unit,
) {
    private val executor: ExecutorService = Executors.newSingleThreadExecutor { r ->
        Thread(r, "nearby_tracker-upload").apply { isDaemon = true }
    }
    private val main = Handler(Looper.getMainLooper())

    /** [appState] is "foreground", "background" or "killed"; see [AppState]. */
    fun upload(loc: Location, appState: String) {
        // Snapshot config and headers on the caller's thread. A token
        // refreshed with updateHeaders() is picked up by the next upload.
        val url = store.config?.uploadUrl ?: return
        val headers = store.headers
        val body = JSONObject()
            .put("lat", loc.latitude)
            .put("lng", loc.longitude)
            .put("accuracy", if (loc.hasAccuracy()) loc.accuracy.toDouble() else UNKNOWN_ACCURACY)
            .put("timestamp", isoUtc(loc.time))
            .put("platform", "android")
            .put("app_state", appState)
            .put("device", Build.MODEL)
            .put("os_version", "Android ${Build.VERSION.RELEASE}")
            .toString()
        try {
            executor.execute { post(url, headers, body) }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            // Already shut down: the service is stopping, so drop the upload.
        }
    }

    /** Lets an in-flight upload finish but accepts no new ones. Called from service onDestroy. */
    fun shutdown() {
        executor.shutdown()
    }

    private fun post(url: String, headers: Map<String, String>, body: String) {
        var conn: HttpURLConnection? = null
        try {
            conn = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = TIMEOUT_MS
                readTimeout = TIMEOUT_MS
                doOutput = true
                useCaches = false
                setRequestProperty("Content-Type", "application/json")
                headers.forEach { (k, v) -> setRequestProperty(k, v) }
            }
            conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            val code = conn.responseCode
            // Drain the body so the connection can be reused (keep-alive).
            runCatching { (if (code < 400) conn.inputStream else conn.errorStream)?.use { it.readBytes() } }
            when {
                code in 200..299 -> Unit
                code == 401 -> report("UNAUTHORIZED")
                else -> report("HTTP $code")
            }
        } catch (e: Exception) {
            report("NETWORK_ERROR: ${e.javaClass.simpleName}: ${e.message}")
        } finally {
            conn?.disconnect()
        }
    }

    private fun report(error: String) = main.post { onError(error) }

    private companion object {
        const val TIMEOUT_MS = 20_000

        /** Formats as "2026-12-13T10:00:00Z", matching the upload contract. */
        fun isoUtc(millis: Long): String =
            SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US)
                .apply { timeZone = TimeZone.getTimeZone("UTC") }
                .format(Date(millis))
    }
}
