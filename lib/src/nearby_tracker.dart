import 'nearby_tracker_platform.dart';
import 'tracker_config.dart';
import 'tracker_exception.dart';
import 'tracker_location.dart';
import 'tracker_permission.dart';

/// Static facade. This is the only class host apps use.
///
/// The members are static because there is exactly one tracker per device
/// and the real state lives natively. Instances would only suggest a
/// separation that does not exist.
///
/// Typical host flow:
/// 1. after login, call [configure] with the backend URL and auth headers;
/// 2. show your own prominent disclosure, then call [requestPermission];
/// 3. call [start];
/// 4. on token refresh, call [updateHeaders]; on logout, call [stop].
abstract final class NearbyTracker {
  static NearbyTrackerPlatform get _platform => NearbyTrackerPlatform.instance;

  /// Stores [config] natively so tracking can continue without Dart, after a
  /// reboot or an app kill.
  ///
  /// Call it again at any time to change settings. A running tracker picks
  /// up the new values.
  ///
  /// Throws an [ArgumentError] if `uploadUrl` is not an absolute `https`
  /// URL.
  static Future<void> configure(TrackerConfig config) async {
    if (!config.hasValidUploadUrl) {
      throw ArgumentError.value(
        config.uploadUrl,
        'uploadUrl',
        'must be an absolute https URL',
      );
    }
    if (config.distanceFilterMeters <= 0 || config.minIntervalMinutes <= 0) {
      throw ArgumentError(
        'distanceFilterMeters and minIntervalMinutes must be > 0',
      );
    }
    await _platform.configure(config);
  }

  /// Replaces the upload headers, for example after an auth token is
  /// refreshed. It takes effect from the next upload, with no restart.
  /// Listen to [onUploadError] for `"UNAUTHORIZED"` to know when to call it.
  static Future<void> updateHeaders(Map<String, String> headers) =>
      _platform.updateHeaders(headers);

  /// The current permission level. It never shows a prompt.
  static Future<TrackerPermission> permissionStatus() =>
      _platform.permissionStatus();

  /// Asks the OS for location permission and returns the resulting level.
  ///
  /// Both platforms escalate in steps. The first grant is usually
  /// [TrackerPermission.whileInUse]. On Android 11+ the user then has to pick
  /// "Allow all the time" in [openAppSettings]. On iOS, calling this again
  /// asks for "Always". Show a disclosure explaining background use before
  /// calling it; app stores require one.
  static Future<TrackerPermission> requestPermission() =>
      _platform.requestPermission();

  /// Opens this app's page in system settings. This is the only way forward
  /// after [TrackerPermission.permanentlyDenied], and the way to grant
  /// "Allow all the time" on Android 11+.
  static Future<void> openAppSettings() => _platform.openAppSettings();

  /// Opens Android's battery-optimisation settings so the user can exempt
  /// the app. Some OEMs kill foreground services anyway without this
  /// exemption. Does nothing on iOS.
  static Future<void> openBatteryOptimizationSettings() =>
      _platform.openBatteryOptimizationSettings();

  /// Opts in and starts background tracking. The state is persisted, so
  /// tracking resumes after reboots and relaunches until [stop] is called.
  ///
  /// Throws a [TrackerException] with code
  /// [TrackerException.notConfigured] if [configure] has not been called, or
  /// [TrackerException.noPermission] without background permission.
  static Future<void> start() => _platform.start();

  /// Opts out and releases every native resource: the service, listeners and
  /// monitors.
  static Future<void> stop() => _platform.stop();

  /// Whether background tracking is currently active.
  static Future<bool> isRunning() => _platform.isRunning();

  /// One high-accuracy fix for foreground use (for example, "find people near
  /// me now"). It is independent of [start] and is never uploaded.
  ///
  /// Times out after 15 s natively. It returns `null` when no fix, not even a
  /// last-known one, is available.
  static Future<TrackerLocation?> getCurrentLocation() =>
      _platform.getCurrentLocation();

  /// Fixes as the native engine processes them.
  ///
  /// This stream only emits while a Flutter engine is attached. Background
  /// uploads do not depend on anyone listening.
  static Stream<TrackerLocation> get onLocation => _platform.onLocation;

  /// Upload failures, for debugging and token refresh.
  ///
  /// `"UNAUTHORIZED"` means HTTP 401: call [updateHeaders] with a fresh
  /// token.
  static Stream<String> get onUploadError => _platform.onUploadError;
}
