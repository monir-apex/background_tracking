package com.eo.nearby_tracker

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.Looper

/**
 * Reports whether a working internet connection exists, and calls
 * [onChange] only when that answer flips.
 *
 * "Working" means INTERNET plus VALIDATED: the OS has actually reached the
 * internet over it. Captive-portal Wi-Fi and similar networks would
 * otherwise count as online, and every upload on them would fail.
 *
 * Only transitions are reported. A Wi-Fi to mobile handover while staying
 * online is not a reconnect, so it does not trigger another "fresh fix"
 * upload.
 *
 * Callbacks arrive on a ConnectivityManager thread. They are posted to the
 * main looper so all service state stays single-threaded.
 */
internal class NetworkMonitor(
    context: Context,
    private val onChange: (online: Boolean) -> Unit,
) {
    private val cm = context.getSystemService(ConnectivityManager::class.java)
    private val main = Handler(Looper.getMainLooper())

    /** Networks currently usable. Main thread only. */
    private val usable = mutableSetOf<Network>()
    private var registered = false

    var isOnline = false
        private set

    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
            val ok = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
            main.post {
                if (ok) usable += network else usable -= network
                publish()
            }
        }

        override fun onLost(network: Network) {
            main.post {
                usable -= network
                publish()
            }
        }
    }

    fun start() {
        if (registered || cm == null) return
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                // Follows the network the system actually routes traffic over.
                cm.registerDefaultNetworkCallback(callback)
            } else {
                // API 23 has no default-network callback, so watch every
                // internet-capable network. The set above treats the device
                // as online while any of them is validated.
                val req = NetworkRequest.Builder()
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    .build()
                cm.registerNetworkCallback(req, callback)
            }
            registered = true
        } catch (_: RuntimeException) {
            // TooManyRequestsException, or a SecurityException on odd ROMs.
            // Assume online so tracking still works; failed uploads are just
            // reported.
            isOnline = true
            onChange(true)
        }
    }

    fun stop() {
        if (registered) runCatching { cm?.unregisterNetworkCallback(callback) }
        registered = false
        main.removeCallbacksAndMessages(null)
        usable.clear()
        isOnline = false
    }

    private fun publish() {
        if (!registered) return // A post arrived after stop().
        val now = usable.isNotEmpty()
        if (now != isOnline) {
            isOnline = now
            onChange(now)
        }
    }
}
