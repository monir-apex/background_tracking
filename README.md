# nearby_tracker

Battery-efficient background location tracking for Flutter. The device's
location is uploaded **directly from native code** to an HTTPS endpoint you
configure, so your backend can answer "who is near me right now?".

- **No third-party dependencies.** It needs only `flutter` and
  `plugin_platform_interface`. Android uses `LocationManager` (no Google Play
  Services). iOS uses CoreLocation, Network and Security.
- **Works without Dart.** Uploads continue when the Flutter engine is dead,
  after the app is swiped away, after a reboot (Android), and after the app
  is killed (iOS).
- **Battery first.** Android uses network positioning plus a passive
  provider; iOS uses significant-change monitoring. GPS is used only for the
  explicit one-shot `getCurrentLocation()`.
- **Opt-in and generic.** Nothing runs until you call `start()`. URLs,
  headers and intervals all come from your `TrackerConfig`.
- **No backlog.** Points taken offline are dropped. When the network comes
  back, one fresh fix is uploaded.

| | Android | iOS |
|---|---|---|
| Minimum OS | API 23 (6.0) | 13.0 |
| Background mechanism | Foreground service (`type=location`) | Significant-change monitoring |
| Survives app kill | ✅ (foreground service keeps running) | ✅ (iOS relaunches the app on movement) |
| Survives reboot | ✅ `BootReceiver` | ✅ (on next significant change) |
| Battery-saver behaviour | OS location interval doubled | No change (significant-change is already lowest power) |

---

## Implementation guide (checklist)

Follow these steps in order to add the plugin to a Flutter app. Each step
links to its detailed section below.

1. **Add the dependency.** Add it from GitHub and run `flutter pub get`
   ([Install](#install)).
2. **Android:** make sure `minSdk` is at least 23 and `compileSdk` is at
   least 34. Optionally add a notification icon ([Android setup](#android-setup)).
3. **iOS:** set the deployment target to 13.0 or later, add the three
   `Info.plist` keys, and add the one-line `AppDelegate` hook
   ([iOS setup](#ios-setup)).
4. **Backend:** create an HTTPS endpoint that accepts the JSON `POST`
   ([Upload request](#upload-request)).
5. **Configure after login:** call `NearbyTracker.configure(...)` with your
   URL and auth headers, and again on every app launch so the token stays fresh
   ([Host integration](#host-integration)).
6. **Ask for permission:** show your own background-location disclosure,
   then call `requestPermission()` until you get `always`.
7. **Start:** call `NearbyTracker.start()` while the app is visible.
8. **Keep the token fresh:** call `updateHeaders()` on token refresh and on
   `UNAUTHORIZED` ([Token refresh](#token-refresh)).
9. **Stop on logout:** call `NearbyTracker.stop()`.
10. **Before release:** complete the Play Console declarations and the App
    Store review notes ([Store review](#store-review-and-oem-notes)).

---

## Install

### From GitHub (recommended)

```yaml
dependencies:
  nearby_tracker:            # the package name, not the repo name
    git:
      url: https://github.com/monir-apex/background_tracking.git
      ref: v0.2.0            # a tag, so `main` changes never reach you by surprise
```

```bash
flutter pub get
```

To upgrade later, change `ref` to the new tag and run
`flutter pub upgrade nearby_tracker`. `ref: main` also works but follows
every push.

### From a local checkout

```yaml
dependencies:
  nearby_tracker:
    path: ../nearby_tracker
```

Then import it:

```dart
import 'package:nearby_tracker/nearby_tracker.dart';
```

### Android setup

The plugin's manifest is merged into your app automatically. It declares:
- the location permissions (coarse, fine, background)
- the foreground-service permissions (`FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_LOCATION`)
- `POST_NOTIFICATIONS`, `RECEIVE_BOOT_COMPLETED`, `INTERNET` and `ACCESS_NETWORK_STATE`
- `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`
- the `LocationService` and `BootReceiver`

Your app needs `compileSdk` 34 or newer and `minSdk` 23 or newer. In
`android/app/build.gradle.kts`:

```kotlin
android {
    compileSdk = 34          // or flutter.compileSdkVersion if it is ≥ 34
    defaultConfig {
        minSdk = 23          // or flutter.minSdkVersion if it is ≥ 23
    }
}
```

**Notification icon (recommended).** Android requires a notification while
tracking. By default the plugin uses your launcher icon, which often shows
as a blank square in the status bar. To use your own, add a white-on-transparent drawable named
`nearby_tracker_notification_icon`:

```
android/app/src/main/res/drawable/nearby_tracker_notification_icon.xml
```

The notification's title and text come from `TrackerConfig`. It uses a
minimum-importance channel, so on most devices it stays collapsed and shows
no status-bar icon.

### iOS setup

**0. Deployment target.** Use iOS 13.0 or later. If you use CocoaPods, set
`platform :ios, '13.0'` (or higher) in `ios/Podfile`. Current Xcode needs
15.0 or later for app targets anyway.

**1. Info.plist.** Add these keys. Without `UIBackgroundModes` → `location`
the plugin cannot track in the background. It logs a warning instead of
crashing.

```xml
<key>NSLocationWhenInUseUsageDescription</key>
<string>Show members near you.</string>
<key>NSLocationAlwaysAndWhenInUseUsageDescription</key>
<string>Let nearby members find you even when the app is closed.</string>
<key>UIBackgroundModes</key>
<array><string>location</string></array>
```

**2. AppDelegate hook (required for tracking after the app is killed).**
When iOS relaunches a killed app in the background for a location event, no
UI scene connects. With Flutter's current UIScene template, that means no
Flutter engine is created and plugins are never registered. Restart tracking
natively at launch:

```swift
import Flutter
import UIKit
import nearby_tracker

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    NearbyTrackerPlugin.resumeTrackingIfNeeded()   // ← add this line
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }
}
```

If your project uses the older template (no `SceneDelegate.swift`, with
`GeneratedPluginRegistrant.register(with: self)` inside
`didFinishLaunchingWithOptions`), add the same line before that call:

```swift
NearbyTrackerPlugin.resumeTrackingIfNeeded()
GeneratedPluginRegistrant.register(with: self)
```

The call is idempotent and does nothing unless the user opted in. Without
it, tracking still works while the app is alive but stops once iOS kills it.

**3. Privacy.** The plugin ships a privacy manifest that declares its
`UserDefaults` use. The location data itself goes to **your** server, so
declare it in your app's privacy manifest and App Store privacy labels
(Location → linked to the user, App Functionality).

---

## Usage

### Host integration

Wrap the plugin in your app's own state layer (Riverpod, Bloc and so on).
The shape is:

```dart
import 'package:nearby_tracker/nearby_tracker.dart';

class NearbySharing {
  /// After login. It is also safe on every app start, which keeps headers fresh.
  Future<void> onLoggedIn(String token) async {
    await NearbyTracker.configure(TrackerConfig(
      uploadUrl: 'https://api.example.com/location',
      headers: {'Authorization': 'Bearer $token'},
      distanceFilterMeters: 300, // default
      minIntervalMinutes: 15,    // default
      notificationTitle: 'Nearby is active',
      notificationText: 'Sharing your approximate location',
    ));
    // 401s only reach Dart while the UI is alive, so also push the current
    // token on every launch (see "Token refresh").
    NearbyTracker.onUploadError.listen((e) {
      if (e == 'UNAUTHORIZED') _refreshTokenAndUpdateHeaders();
    });
  }

  /// Called when the user turns "Share my location" on.
  Future<bool> enable(BuildContext context) async {
    // 1. Show your own prominent disclosure first. Google Play and the App
    //    Store both require it before asking for background location.
    if (!await showBackgroundLocationDisclosure(context)) return false;

    // 2. Ask. Both OSes escalate in steps.
    var p = await NearbyTracker.requestPermission();
    if (p == TrackerPermission.whileInUse) {
      // iOS: asking again offers the one-time "Change to Always Allow" prompt.
      // Android 11+: "Allow all the time" exists only in Settings.
      p = await NearbyTracker.requestPermission();
      if (p == TrackerPermission.whileInUse) {
        await NearbyTracker.openAppSettings(); // Re-check status when the app resumes.
        return false;
      }
    }
    if (p != TrackerPermission.always) return false; // denied / permanentlyDenied / restricted

    // 3. Optional, Android: ask to be exempt from battery optimisation.
    //    Strongly recommended on Xiaomi, Huawei, Samsung and similar devices.
    await NearbyTracker.openBatteryOptimizationSettings();

    // 4. Go. This persists the opt-in, so it survives restarts and reboots.
    try {
      await NearbyTracker.start();
      return true;
    } on TrackerException catch (e) {
      // NOT_CONFIGURED, NO_PERMISSION, START_FAILED (Android 12+ when called from the background)
      debugPrint('start failed: $e');
      return false;
    }
  }

  Future<void> onTokenRefreshed(String token) =>
      NearbyTracker.updateHeaders({'Authorization': 'Bearer $token'});

  /// On logout, or when the user turns sharing off. Releases everything.
  Future<void> onLoggedOut() => NearbyTracker.stop();
}
```

`getCurrentLocation()` is independent of `start()`. It returns one
high-accuracy fix (15 s timeout) for foreground use, for example to search
nearby users right now, and never uploads anything.

### API

| Member | Purpose |
|---|---|
| `configure(TrackerConfig)` | Stores URL, headers and throttle settings natively. Call again to change them; a running tracker picks them up. Throws `ArgumentError` for a non-https URL. |
| `updateHeaders(Map)` | Replaces upload headers, for example after a token refresh. Applies from the next upload. |
| `permissionStatus()` | Current `TrackerPermission`. Never shows a prompt. |
| `requestPermission()` | Shows the next OS prompt in the flow and returns the result. |
| `openAppSettings()` | The app's settings page. The only way forward after `permanentlyDenied`. |
| `openBatteryOptimizationSettings()` | Android: battery exemption dialog or list. iOS: no-op. |
| `start()` / `stop()` | Opt in and out. `stop()` releases the service, listeners and monitors, and deletes the stored last location. |
| `isRunning()` | Whether background tracking is active. |
| `getCurrentLocation()` | One-shot fix, or `null` if none is available. |
| `onLocation` | Fixes as the native engine processes them. Emits only while a Flutter engine is attached. |
| `onUploadError` | `UNAUTHORIZED` (HTTP 401), `HTTP <code>`, or `NETWORK_ERROR: …` |

**`TrackerPermission`**: `denied` (not decided yet), `whileInUse`, `always`,
`permanentlyDenied` (the OS will not ask again), `restricted` (iOS parental
controls or MDM).

**`TrackerException.code`**: `NOT_CONFIGURED`, `NO_PERMISSION`,
`LOCATION_DISABLED`, `TIMEOUT`. Also `INVALID_CONFIG`, `START_FAILED` and
`REQUEST_IN_PROGRESS`.

---

## How it behaves

For every location fix, on both platforms:

```
drop it if the user is not opted in, or there is no internet
drop it if accuracy is worse than 1000 m
upload if  moved ≥ distanceFilterMeters since the last upload
          (or it is the one fix right after start() / reconnect)
```

- **Offline:** fixes are dropped, with no queue and no retry. On Android
  location updates pause completely; on iOS only uploads are skipped.
- **Back online:** one fresh, low-power fix is uploaded at once, skipping the
  throttle. A fix taken in the last 2 minutes is reused instead of powering
  up a new one.
- **Failed upload:** reported on `onUploadError`, not retried. The next
  qualifying fix tries again.
- **Stationary devices:** there is no time-based heartbeat. A device that
  does not move uploads nothing, possibly for hours. **Your backend
  should treat "no recent update" as "still where last seen"** rather than
  "gone".

### Upload request

```
POST {uploadUrl}
Content-Type: application/json
{your headers}

{ "lat": 23.7808, "lng": 90.4106, "accuracy": 120.0,
  "timestamp": "2026-12-13T10:00:00Z", "platform": "android",
  "app_state": "killed", "device": "Pixel 7", "os_version": "Android 17" }
```

The timeout is 20 s, and any 2xx counts as success. `accuracy` is in metres.
`timestamp` is when the fix was taken, in UTC.

- `app_state`: `foreground` (app on screen), `background` (app open but
  not visible), or `killed` (no UI: swiped away, rebooted, or relaunched by
  iOS for a location event; only the native tracker is running).
- `device`: Android `Build.MODEL` (`Pixel 7`, `SM-S911B`); on iOS a readable
  name for known models (`iPhone 14`), else the hardware identifier
  (`iPhone18,3`).
- `os_version`: `Android 17`, `iOS 18.2`.

### Token refresh

When the server answers 401, `onUploadError` emits `"UNAUTHORIZED"`. Call
`updateHeaders()` with a fresh token. While the app is closed nobody is
listening, so **also call `updateHeaders()` (or `configure()`) on every app
launch** with your current token.

### Suggested backend contract

- `POST /location`: upsert the user's last location and `updated_at`.
- `GET /nearby-users?lat=&lng=&radius=`: opted-in users within the radius.
  Return rounded distances only, never raw coordinates of other users.

---

## Store review and OEM notes

### Google Play

- **Background location declaration.** `ACCESS_BACKGROUND_LOCATION` requires
  the *Location permissions* declaration in Play Console: a description of
  the feature and a short video showing the prominent disclosure, then the
  permission prompt.
- **Prominent disclosure.** Before `requestPermission()`, show an in-app
  screen saying that location is collected *in the background*, *what for*,
  and *who sees it*. This is mandatory under Play policy.
- **Foreground service type.** Android 14+ requires declaring the
  `location` foreground-service type in Play Console (App content →
  Foreground service permissions).
- **`REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`.** Play allows this permission
  only when the app's core function needs it. If you cannot justify it,
  remove it in your app's manifest. `openBatteryOptimizationSettings()`
  then opens the system list instead of the direct dialog:

  ```xml
  <manifest xmlns:android="http://schemas.android.com/apk/res/android"
            xmlns:tools="http://schemas.android.com/tools">
    <uses-permission android:name="android.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS"
                     tools:node="remove"/>
  </manifest>
  ```

### App Store

- In App Review notes, explain why Always location is needed and how to
  reach the feature.
- iOS periodically asks users "Allow X to continue using your location in
  the background?". That is expected, and the plugin keeps working if they
  confirm.

### Android OEM battery killers

Xiaomi (MIUI/HyperOS), Huawei, Oppo, Vivo, OnePlus and Samsung may kill
foreground services despite the notification. Guide users to:
- exempt the app from battery optimisation (`openBatteryOptimizationSettings()`)
- **Xiaomi:** enable *Autostart*
- **Samsung:** add the app to *Never sleeping apps*
- **Huawei:** set the app to *Manage manually* under App launch

See [dontkillmyapp.com](https://dontkillmyapp.com) for per-vendor steps.

---

## Limitations

- **Android 12+:** `start()` must be called while the app is visible, or it
  throws `START_FAILED`. Restarts after reboot or update are exempt.
- **Android headers** are kept in app-private `SharedPreferences`, not
  encrypted. Encryption would need `androidx.security`, which the
  zero-dependency rule forbids. On iOS, headers are kept in the Keychain.
- **iOS significant-change** needs a cellular radio to work well. Wi-Fi-only
  iPads update rarely.
- **iOS Low Power Mode** has no effect: uploads are distance-only and
  significant-change monitoring has no frequency setting.

## Example

`example/` is a single-screen demo that exercises every API. Point it at a
request-catcher URL (for example webhook.site) to watch uploads arrive.
