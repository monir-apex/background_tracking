# nearby_tracker — build instructions (source of truth)

You are building **`nearby_tracker`**, a Flutter **plugin** that tracks the
user's location in the background, battery-efficiently, only while a network
is available, and uploads it to a configurable HTTP endpoint. A host app uses
it to answer "who is near me right now?".

Follow this file exactly. Work phase by phase (see **Phases**), finish each
phase's acceptance checks before starting the next, and tick the checkbox in
this file when a phase is done.

---

## 0. Hard rules (non-negotiable)

- **Zero third-party dependencies.** `pubspec.yaml` `dependencies:` contains
  only `flutter` and `plugin_platform_interface` (official, allowed). No
  geolocator, workmanager, permission_handler, http, dio, etc.
  Android: no Google Play Services; use `android.location.LocationManager`.
  iOS: only Apple frameworks (`CoreLocation`, `Network`, `Security`).
- **Native code uploads by itself.** The Flutter engine may be dead in the
  background — never route background uploads through Dart.
- **Generic.** No app-specific URLs, keys or business logic. Everything comes
  from `TrackerConfig`.
- **Opt-in.** Nothing tracks until the host calls `start()`. `stop()` must
  release every resource (service, listeners, monitors).
- **Battery first.** Never use continuous high-accuracy GPS in background.
  High accuracy is allowed only for one-shot `getCurrentLocation()`.
- **No backlog.** Offline → drop points. Back online → one fresh fix → upload.
- Kotlin for Android, Swift for iOS. Dart null-safe, `flutter analyze` clean.
- Write `///` doc comments explaining *why* on every public API and every
  non-obvious native decision.

---

## 1. Project setup

```bash
# run from the parent folder (this CLAUDE.md lives in ./nearby_tracker)
flutter create --template=plugin --platforms=android,ios \
  --org com.eo --project-name nearby_tracker -a kotlin -i swift nearby_tracker
```

- Android `minSdk` = 23, `compileSdk`/`targetSdk` = 34.
- iOS deployment target = 13.0 (update `ios/nearby_tracker.podspec`).
- Plugin class names: `NearbyTrackerPlugin` (Android + iOS).
- Example app iOS target = 15.0 (current Xcode rejects < 15 for apps); the
  plugin itself still supports 13.0.

---

## 2. Final structure

```
nearby_tracker/
├─ lib/
│  ├─ nearby_tracker.dart                 # exports public API only
│  └─ src/
│     ├─ nearby_tracker.dart              # static facade class
│     ├─ nearby_tracker_platform.dart     # PlatformInterface
│     ├─ method_channel_nearby_tracker.dart
│     ├─ tracker_config.dart
│     ├─ tracker_location.dart
│     ├─ tracker_permission.dart
│     └─ tracker_exception.dart
├─ android/src/main/
│  ├─ AndroidManifest.xml
│  └─ kotlin/com/eo/nearby_tracker/
│     ├─ NearbyTrackerPlugin.kt           # channels, permission requests
│     ├─ LocationService.kt               # foreground service (type=location)
│     ├─ LocationEngine.kt                # LocationManager wrapper + throttle
│     ├─ NetworkMonitor.kt                # ConnectivityManager.NetworkCallback
│     ├─ LocationUploader.kt              # HttpURLConnection POST, own thread
│     ├─ ConfigStore.kt                   # SharedPreferences
│     ├─ PowerMonitor.kt                  # PowerManager.isPowerSaveMode
│     └─ BootReceiver.kt                  # restart after reboot
├─ ios/nearby_tracker/Sources/nearby_tracker/   # SwiftPM layout (Flutter ≥3.24); podspec points here too
│  ├─ NearbyTrackerPlugin.swift           # channels
│  ├─ LocationEngine.swift                # CLLocationManager + throttle
│  ├─ NetworkMonitor.swift                # NWPathMonitor
│  ├─ LocationUploader.swift              # URLSession + background task
│  ├─ ConfigStore.swift                   # UserDefaults + Keychain
│  └─ PowerMonitor.swift                  # ProcessInfo.isLowPowerModeEnabled
├─ example/                               # demo app exercising every API
└─ test/                                  # Dart unit tests (mock platform)
```

---

## 3. Dart API (implement exactly)

```dart
/// Static facade — the only class host apps touch.
class NearbyTracker {
  static Future<void> configure(TrackerConfig config);
  static Future<void> updateHeaders(Map<String, String> headers);
  static Future<TrackerPermission> permissionStatus();
  static Future<TrackerPermission> requestPermission();
  static Future<void> openAppSettings();
  static Future<void> openBatteryOptimizationSettings(); // Android only; no-op iOS
  static Future<void> start();   // throws TrackerException if not configured / no permission
  static Future<void> stop();
  static Future<bool> isRunning();
  static Future<TrackerLocation?> getCurrentLocation(); // one-shot, 15 s timeout
  static Stream<TrackerLocation> get onLocation;        // only while engine alive
  static Stream<String> get onUploadError;              // debug visibility
}

class TrackerConfig {
  final String uploadUrl;                 // required, https
  final Map<String, String> headers;      // e.g. {'Authorization': 'Bearer x'}
  final int distanceFilterMeters;         // default 300
  final int minIntervalMinutes;           // default 15
  final String notificationTitle;         // default 'Nearby is active'
  final String notificationText;          // default 'Sharing your approximate location'
  Map<String, dynamic> toMap();
}

class TrackerLocation {
  final double lat, lng, accuracy;
  final DateTime timestamp;               // UTC
  factory TrackerLocation.fromMap(Map map);
  Map<String, dynamic> toJson();
}

enum TrackerPermission { denied, whileInUse, always, permanentlyDenied, restricted }

class TrackerException implements Exception {
  final String code;   // NOT_CONFIGURED, NO_PERMISSION, LOCATION_DISABLED, TIMEOUT
  final String message;
}
```

### Channel contract

- MethodChannel: `com.eo.nearby_tracker/methods`
- EventChannel: `com.eo.nearby_tracker/locations` → `Map` (TrackerLocation)
- EventChannel: `com.eo.nearby_tracker/errors` → `String`

| Method | Args | Returns |
|---|---|---|
| `configure` | `TrackerConfig.toMap()` | null |
| `updateHeaders` | `{headers: Map}` | null |
| `permissionStatus` | – | String (enum name) |
| `requestPermission` | – | String (enum name) |
| `openAppSettings` | – | null |
| `openBatteryOptimizationSettings` | – | null |
| `start` / `stop` | – | null |
| `isRunning` | – | bool |
| `getCurrentLocation` | – | Map or null |

Errors → `PlatformException(code: <TrackerException code>)`, mapped to
`TrackerException` in Dart.

### Upload request (native → backend)

```
POST {uploadUrl}
Content-Type: application/json
{headers...}

{ "lat": 23.7808, "lng": 90.4106, "accuracy": 120.0,
  "timestamp": "2026-12-13T10:00:00Z", "platform": "android",
  "app_state": "killed", "device": "Pixel 7", "os_version": "Android 17" }
```
- `app_state` ∈ `foreground` | `background` | `killed` (no activity / no
  engine attached; only the native tracker runs). `device` = Android
  `Build.MODEL`, iOS mapped model name or hardware id. (Added 2026-12-14.)
- Timeout 20 s. Success = 2xx. On failure: emit to `onUploadError`, do **not**
  retry or queue; next qualifying location will try again.
- HTTP 401 → emit `"UNAUTHORIZED"` so the host can refresh token via
  `updateHeaders`.

---

## 4. Core algorithm (identical on both platforms)

```
onLocation(loc):
  if !optIn or !networkAvailable: return
  if loc.accuracy > 1000: return                     # junk fix
  moved = last == null || distance(last, loc) >= distanceFilterMeters
  if moved:          # distance-only; NO time heartbeat (decided 2026-12-14)
      upload(loc); last = loc; lastUploadAt = now   # persist both
  emit loc to onLocation (if engine attached)

onNetworkAvailable():
  resume location updates
  requestSingleFix() -> onLocation(fix) bypassing throttle once

onNetworkLost():
  pause location updates (Android) / skip uploads (iOS)
```

Persist: `optIn`, `config`, `headers`, `lastLat`, `lastLng`, `lastUploadAt`.

---

## 5. Android specifics

**Manifest (plugin's `AndroidManifest.xml`, merged into host):**
```xml
<uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION"/>
<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION"/>
<uses-permission android:name="android.permission.ACCESS_BACKGROUND_LOCATION"/>
<uses-permission android:name="android.permission.FOREGROUND_SERVICE"/>
<uses-permission android:name="android.permission.FOREGROUND_SERVICE_LOCATION"/>
<uses-permission android:name="android.permission.POST_NOTIFICATIONS"/>
<uses-permission android:name="android.permission.RECEIVE_BOOT_COMPLETED"/>
<uses-permission android:name="android.permission.INTERNET"/>
<uses-permission android:name="android.permission.ACCESS_NETWORK_STATE"/>
<uses-permission android:name="android.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS"/>

<application>
  <service android:name=".LocationService"
           android:foregroundServiceType="location"
           android:exported="false"/>
  <receiver android:name=".BootReceiver" android:exported="false">
    <intent-filter>
      <action android:name="android.intent.action.BOOT_COMPLETED"/>
      <action android:name="android.intent.action.MY_PACKAGE_REPLACED"/>
    </intent-filter>
  </receiver>
</application>
```

- **Permissions:** implement `ActivityAware` + `RequestPermissionsResultListener`.
  Flow: request FINE+COARSE → if granted and API ≥ 30, return `whileInUse`
  (host then calls `openAppSettings()` for "Allow all the time"); API 29 may
  request BACKGROUND directly. API ≥ 33 also request POST_NOTIFICATIONS.
  `permanentlyDenied` = denied and `shouldShowRequestPermissionRationale` false
  after a prior request (track with a pref flag).
- **LocationEngine:** `LocationManager.requestLocationUpdates(NETWORK_PROVIDER,
  minTimeMs, minDistanceM, listener, looper)` + `PASSIVE_PROVIDER` (free piggy
  back on other apps' fixes). Fall back to `GPS_PROVIDER` only if network
  provider is disabled. `minTimeMs = minIntervalMinutes*60_000/2`,
  `minDistanceM = distanceFilterMeters`.
- **One-shot fix:** `getCurrentLocation` (API 30+) or `requestSingleUpdate`
  with `GPS_PROVIDER`, 15 s timeout, fallback to `getLastKnownLocation`.
- **LocationService:** `startForeground` with `FOREGROUND_SERVICE_TYPE_LOCATION`
  (API 29+), notification channel `nearby_tracker` with `IMPORTANCE_MIN`.
  `START_STICKY`. Owns LocationEngine + NetworkMonitor + PowerMonitor.
- **NetworkMonitor:** `registerDefaultNetworkCallback`; require
  `NET_CAPABILITY_INTERNET` + `NET_CAPABILITY_VALIDATED`.
- **LocationUploader:** `HttpURLConnection` on a single-thread `Executor`.
- **BootReceiver:** if `optIn` persisted and background permission granted →
  `startForegroundService`.
- **PowerMonitor:** listen to `ACTION_POWER_SAVE_MODE_CHANGED`.

## 6. iOS specifics

**Host Info.plist (document in README; example app must include):**
```xml
<key>NSLocationWhenInUseUsageDescription</key>
<string>Show members near you.</string>
<key>NSLocationAlwaysAndWhenInUseUsageDescription</key>
<string>Let nearby members find you even when the app is closed.</string>
<key>UIBackgroundModes</key>
<array><string>location</string></array>
```

- **Permissions:** first call → `requestWhenInUseAuthorization()`; if already
  `whileInUse` → `requestAlwaysAuthorization()`. Resolve via
  `locationManagerDidChangeAuthorization`. `.denied` → `permanentlyDenied`.
- **LocationEngine:** `startMonitoringSignificantLocationChanges()` only (no
  `startUpdatingLocation` in background). Set
  `allowsBackgroundLocationUpdates = true`,
  `pausesLocationUpdatesAutomatically = true`,
  `desiredAccuracy = kCLLocationAccuracyHundredMeters`.
- **Relaunch after kill:** in `NearbyTrackerPlugin.register`, if
  `ConfigStore.optIn == true` → recreate `LocationEngine` and restart
  significant-change monitoring immediately (iOS relaunches the app with
  `.location` launch key and delivers the update to the new manager).
  **Note (found in P6):** with Flutter's UIScene template, plugins are only
  registered when a scene's FlutterViewController creates the engine, and a
  background location relaunch connects no scene, so `register` never runs.
  Hosts must also call `NearbyTrackerPlugin.resumeTrackingIfNeeded()` from
  `AppDelegate.application(_:didFinishLaunchingWithOptions:)` (example app
  does; README must document it).
- **One-shot fix:** `requestLocation()` with `kCLLocationAccuracyBest`, 15 s timeout.
- **NetworkMonitor:** `NWPathMonitor`, `path.status == .satisfied`.
- **LocationUploader:** `URLSession` wrapped in
  `UIApplication.shared.beginBackgroundTask` / `endBackgroundTask`.
- **ConfigStore:** headers in **Keychain** (`kSecClassGenericPassword`,
  `kSecAttrAccessibleAfterFirstUnlock`), everything else `UserDefaults`.
- **PowerMonitor:** `NSProcessInfoPowerStateDidChange` notification.

---

## 7. Example app

Single screen with buttons: Configure (uses a placeholder URL from a text
field), Request permission, Open settings, Battery settings (Android), Start,
Stop, Get current location. Shows: permission status, running state, last 20
locations from `onLocation`, last upload errors. Example app may use
`setState` (it is a demo, not the host app).

---

## 8. Phases

- [x] **P1 Scaffold** — create plugin, Dart models, platform interface,
  method-channel impl, all methods stubbed natively (`result.success(null)`).
  ✅ `flutter analyze` clean; Dart unit tests for model `toMap`/`fromMap`
  and exception mapping pass (`flutter test`).
- [x] **P2 Android permissions + one-shot** _(✅ verified on Pixel 7 / Android 17, 2026-12-14)_ — permission flow, settings
  intents, `getCurrentLocation`.
  ✅ example app shows correct status for each grant choice; one-shot returns a fix.
- [x] **P3 Android background** _(✅ verified on Pixel 7 / Android 17 — foreground, background, killed uploads to Firebase, 2026-12-14)_ — LocationService, LocationEngine, NetworkMonitor,
  Uploader, ConfigStore, throttle algorithm.
  ✅ uploads reach a test endpoint (e.g. a webhook.site URL) with app
  backgrounded and swiped away; airplane mode stops uploads; reconnect sends one fix.
- [x] **P4 Android resilience** _(builds + tests pass; on-device reboot/battery-saver check still pending)_ — BootReceiver, PowerMonitor, 401 handling.
  ✅ tracking resumes after reboot; battery saver doubles interval.
- [x] **P5 iOS permissions + one-shot** _(builds + tests pass; on-device check still pending)_ — same as P2 for iOS.
- [x] **P6 iOS background** _(builds + tests pass; on-device killed-app/500 m check still pending)_ — significant-change, relaunch, NWPathMonitor,
  Keychain, uploader with background task.
  ✅ uploads arrive after app killed and device moved > 500 m.
- [x] **P7 iOS resilience** _(builds + tests pass; on-device Low Power Mode/401 check still pending)_ — Low Power Mode, 401 handling.
- [x] **P8 Docs** — README: install, Info.plist, Play Store background-location
  declaration, OEM battery-optimisation note, host-app integration snippet.
  CHANGELOG `0.1.0`.

## 9. Verify before finishing any phase

```bash
flutter analyze
flutter test
cd example && flutter build apk --debug
cd example && flutter build ios --debug --no-codesign
```
Also confirm: `pubspec.yaml` has no new dependencies; `stop()` leaves no
running service / listener (check `adb shell dumpsys activity services
com.eo.nearby_tracker_example` on Android).

## 10. Manual test checklist (real devices)

- [ ] Permission: denied / while-in-use / always / permanently denied
- [ ] App backgrounded, killed, device rebooted
- [ ] Wi-Fi ↔ mobile data ↔ offline transitions
- [ ] Stationary 1 h → 0 uploads (distance-only)
- [ ] Moving → upload roughly every `distanceFilterMeters`
- [ ] Battery saver / Low Power Mode
- [ ] Token refresh via `updateHeaders` while running; 401 surfaced
- [ ] Xiaomi / Samsung / Pixel / iPhone
- [ ] 24 h battery drain ≤ ~3%

---

## 11. Host app integration (reference — done in host repo, not here)

```yaml
dependencies:
  nearby_tracker:
    path: ../nearby_tracker
```
Host wraps the plugin in its own state layer (e.g. Riverpod notifier holding
opt-in + permission + running state), calls `configure` after login,
`updateHeaders` on token refresh, `stop()` on logout, and shows a prominent
disclosure before `requestPermission()`.

Backend contract expected by hosts:
- `POST /location` — upsert user's last location + `updated_at`.
- `GET /nearby-users?lat=&lng=&radius=` — opted-in users within radius,
  `updated_at` within last N minutes, rounded distance only.
