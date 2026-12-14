import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'method_channel_nearby_tracker.dart';
import 'tracker_config.dart';
import 'tracker_location.dart';
import 'tracker_permission.dart';

/// The contract every platform implementation fulfils.
///
/// This uses `PlatformInterface` with a verify token so implementations have
/// to `extend` this class instead of `implement`ing it. New methods can then
/// be added later without breaking other implementations. Tests swap in a
/// fake through [instance].
abstract class NearbyTrackerPlatform extends PlatformInterface {
  /// Constructs the platform interface. Subclasses must call `super()`.
  NearbyTrackerPlatform() : super(token: _token);

  static final Object _token = Object();

  static NearbyTrackerPlatform _instance = MethodChannelNearbyTracker();

  /// The active implementation. Defaults to [MethodChannelNearbyTracker].
  static NearbyTrackerPlatform get instance => _instance;

  /// Replaces the implementation, either with a platform-specific one or with
  /// a mock in tests.
  static set instance(NearbyTrackerPlatform instance) {
    PlatformInterface.verifyToken(instance, _token);
    _instance = instance;
  }

  /// See `NearbyTracker.configure`.
  Future<void> configure(TrackerConfig config) =>
      throw UnimplementedError('configure() has not been implemented.');

  /// See `NearbyTracker.updateHeaders`.
  Future<void> updateHeaders(Map<String, String> headers) =>
      throw UnimplementedError('updateHeaders() has not been implemented.');

  /// See `NearbyTracker.permissionStatus`.
  Future<TrackerPermission> permissionStatus() =>
      throw UnimplementedError('permissionStatus() has not been implemented.');

  /// See `NearbyTracker.requestPermission`.
  Future<TrackerPermission> requestPermission() =>
      throw UnimplementedError('requestPermission() has not been implemented.');

  /// See `NearbyTracker.openAppSettings`.
  Future<void> openAppSettings() =>
      throw UnimplementedError('openAppSettings() has not been implemented.');

  /// See `NearbyTracker.openBatteryOptimizationSettings`.
  Future<void> openBatteryOptimizationSettings() => throw UnimplementedError(
    'openBatteryOptimizationSettings() has not been implemented.',
  );

  /// See `NearbyTracker.start`.
  Future<void> start() =>
      throw UnimplementedError('start() has not been implemented.');

  /// See `NearbyTracker.stop`.
  Future<void> stop() =>
      throw UnimplementedError('stop() has not been implemented.');

  /// See `NearbyTracker.isRunning`.
  Future<bool> isRunning() =>
      throw UnimplementedError('isRunning() has not been implemented.');

  /// See `NearbyTracker.getCurrentLocation`.
  Future<TrackerLocation?> getCurrentLocation() => throw UnimplementedError(
    'getCurrentLocation() has not been implemented.',
  );

  /// See `NearbyTracker.onLocation`.
  Stream<TrackerLocation> get onLocation =>
      throw UnimplementedError('onLocation has not been implemented.');

  /// See `NearbyTracker.onUploadError`.
  Stream<String> get onUploadError =>
      throw UnimplementedError('onUploadError has not been implemented.');
}
