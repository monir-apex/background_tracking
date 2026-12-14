## 0.2.0

* **Breaking (upload behaviour):** uploads are distance-only. The
  `minIntervalMinutes` heartbeat is removed, so a stationary device sends
  nothing. `minIntervalMinutes` now only sets Android's location-request
  interval; iOS ignores it.
* Upload body adds `app_state` (`foreground` / `background` / `killed`),
  `device` (e.g. `Pixel 7`, `iPhone 14`) and `os_version`
  (e.g. `Android 17`, `iOS 18.2`).

## 0.1.0

Initial release.

* Static `NearbyTracker` API: `configure`, `updateHeaders`, `permissionStatus`,
  `requestPermission`, `openAppSettings`, `openBatteryOptimizationSettings`,
  `start`, `stop`, `isRunning`, `getCurrentLocation`, `onLocation`,
  `onUploadError`.
* Native uploads (JSON POST, 20 s timeout, no retry or queue) that work
  without a running Flutter engine. HTTP 401 is surfaced as `UNAUTHORIZED`.
* Shared throttle: upload on ≥ `distanceFilterMeters` moved or
  `minIntervalMinutes` elapsed. Fixes worse than 1000 m are dropped, and the
  interval doubles in battery saver or Low Power Mode.
* Offline fixes are dropped. On reconnect, one fresh fix bypasses the throttle.
* **Android:** a `location` foreground service using `LocationManager`
  (NETWORK + PASSIVE, with GPS only as a fallback), a validated-network
  monitor, restart after reboot or app update, and a stepwise permission
  flow that includes `permanentlyDenied` detection.
* **iOS:** significant-change monitoring, relaunch after kill via
  `NearbyTrackerPlugin.resumeTrackingIfNeeded()`, `NWPathMonitor`, headers in
  the Keychain, uploads inside background tasks, and a privacy manifest.
* Zero third-party dependencies.
