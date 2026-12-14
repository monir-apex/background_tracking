import 'package:flutter/services.dart';

/// The single error type thrown by `NearbyTracker`.
///
/// Native code reports failures as `PlatformException`s whose `code` is one of
/// the constants below. They are converted to this type so host apps can
/// `catch (e) on TrackerException` without depending on `flutter/services`
/// and can branch on a small, stable set of [code]s.
class TrackerException implements Exception {
  /// Creates an exception with a machine-readable [code] and a
  /// human-readable [message].
  const TrackerException(this.code, this.message);

  /// `start()` was called before `configure()`. Without an upload URL the
  /// native side would collect locations it can never deliver.
  static const String notConfigured = 'NOT_CONFIGURED';

  /// The location permission needed for the requested operation is missing.
  static const String noPermission = 'NO_PERMISSION';

  /// Location services are switched off at the OS level.
  static const String locationDisabled = 'LOCATION_DISABLED';

  /// A one-shot fix did not arrive in time.
  static const String timeout = 'TIMEOUT';

  /// One of [notConfigured], [noPermission], [locationDisabled], [timeout].
  ///
  /// Other native codes are passed through unchanged rather than collapsed,
  /// so nothing is hidden while debugging. Android can also report:
  /// - `INVALID_CONFIG`: the config was rejected natively.
  /// - `START_FAILED`: Android 12+ refused to start the foreground service
  ///   from the background. Call `start()` while the app is visible.
  /// - `REQUEST_IN_PROGRESS`: a permission dialog is already showing.
  final String code;

  /// Human-readable details, meant for logs rather than end users.
  final String message;

  @override
  String toString() => 'TrackerException($code): $message';

  @override
  bool operator ==(Object other) =>
      other is TrackerException &&
      other.code == code &&
      other.message == message;

  @override
  int get hashCode => Object.hash(code, message);
}

/// Converts a native [PlatformException] into a [TrackerException].
///
/// Kept outside the public export so the conversion stays an implementation
/// detail of the method-channel layer.
TrackerException trackerExceptionFromPlatform(PlatformException e) =>
    TrackerException(e.code, e.message ?? e.code);
