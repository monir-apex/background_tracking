import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'nearby_tracker_platform.dart';
import 'tracker_config.dart';
import 'tracker_exception.dart';
import 'tracker_location.dart';
import 'tracker_permission.dart';

/// Default [NearbyTrackerPlatform], which talks to the Kotlin and Swift
/// plugins over platform channels.
///
/// This layer only serialises calls and converts errors. All tracking logic
/// lives natively, because native code has to keep working when no Flutter
/// engine is running.
class MethodChannelNearbyTracker extends NearbyTrackerPlatform {
  /// Request/response calls. See the channel contract in CLAUDE.md.
  @visibleForTesting
  static const MethodChannel methodChannel = MethodChannel(
    'com.eo.nearby_tracker/methods',
  );

  /// Location fixes, sent while the engine is attached.
  @visibleForTesting
  static const EventChannel locationChannel = EventChannel(
    'com.eo.nearby_tracker/locations',
  );

  /// Upload failures, as strings such as `"UNAUTHORIZED"`.
  @visibleForTesting
  static const EventChannel errorChannel = EventChannel(
    'com.eo.nearby_tracker/errors',
  );

  /// Native side's one-shot timeout is 15 s; this Dart-side backstop is a
  /// little longer so the native timeout normally wins (and reports the
  /// precise reason), but a lost reply can never hang the caller forever.
  static const Duration _currentLocationBackstop = Duration(seconds: 20);

  // Cached so every listener shares one native subscription; a second
  // receiveBroadcastStream() would otherwise re-run onListen natively.
  Stream<TrackerLocation>? _onLocation;
  Stream<String>? _onUploadError;

  /// Invokes [method] and converts `PlatformException` into
  /// [TrackerException] so callers only ever see one error type.
  Future<T?> _invoke<T>(String method, [Object? args]) async {
    try {
      return await methodChannel.invokeMethod<T>(method, args);
    } on PlatformException catch (e) {
      throw trackerExceptionFromPlatform(e);
    }
  }

  @override
  Future<void> configure(TrackerConfig config) =>
      _invoke<void>('configure', config.toMap());

  @override
  Future<void> updateHeaders(Map<String, String> headers) =>
      _invoke<void>('updateHeaders', {'headers': Map.of(headers)});

  @override
  Future<TrackerPermission> permissionStatus() async =>
      trackerPermissionFromName(await _invoke<String>('permissionStatus'));

  @override
  Future<TrackerPermission> requestPermission() async =>
      trackerPermissionFromName(await _invoke<String>('requestPermission'));

  @override
  Future<void> openAppSettings() => _invoke<void>('openAppSettings');

  @override
  Future<void> openBatteryOptimizationSettings() =>
      _invoke<void>('openBatteryOptimizationSettings');

  @override
  Future<void> start() => _invoke<void>('start');

  @override
  Future<void> stop() => _invoke<void>('stop');

  @override
  Future<bool> isRunning() async => await _invoke<bool>('isRunning') ?? false;

  @override
  Future<TrackerLocation?> getCurrentLocation() async {
    final map = await _invoke<Map<dynamic, dynamic>>('getCurrentLocation')
        .timeout(
          _currentLocationBackstop,
          onTimeout: () => throw const TrackerException(
            TrackerException.timeout,
            'No reply from native getCurrentLocation',
          ),
        );
    return map == null ? null : TrackerLocation.fromMap(map);
  }

  @override
  Stream<TrackerLocation> get onLocation => _onLocation ??= locationChannel
      .receiveBroadcastStream()
      .handleError(_rethrowAsTrackerException)
      .map((e) => TrackerLocation.fromMap(e as Map<dynamic, dynamic>));

  @override
  Stream<String> get onUploadError => _onUploadError ??= errorChannel
      .receiveBroadcastStream()
      .handleError(_rethrowAsTrackerException)
      .map((e) => e as String);

  static Never _rethrowAsTrackerException(Object e, StackTrace st) {
    if (e is PlatformException) {
      Error.throwWithStackTrace(trackerExceptionFromPlatform(e), st);
    }
    Error.throwWithStackTrace(e, st);
  }
}
