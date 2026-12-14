/// Everything the native side needs in order to track and upload without
/// Dart.
///
/// Native code persists the whole config when `configure()` is called. That
/// is how a service restarted after a reboot, or an iOS relaunch after the
/// app was killed, can keep uploading even though the Flutter engine never
/// starts. Nothing about any particular app is hard-coded in the plugin; it
/// all lives here.
class TrackerConfig {
  /// Creates a config.
  ///
  /// [uploadUrl] must be `https`. Location is sensitive, and iOS ATS and the
  /// Android cleartext policy would block `http` in release builds anyway.
  /// The plugin's `configure()` checks this at runtime as well, because
  /// these asserts only run in debug builds.
  const TrackerConfig({
    required this.uploadUrl,
    this.headers = const {},
    this.distanceFilterMeters = 300,
    this.minIntervalMinutes = 15,
    this.notificationTitle = 'Nearby is active',
    this.notificationText = 'Sharing your approximate location',
  }) : assert(distanceFilterMeters > 0, 'distanceFilterMeters must be > 0'),
       assert(minIntervalMinutes > 0, 'minIntervalMinutes must be > 0');

  /// Endpoint that receives `POST` requests with the location JSON.
  final String uploadUrl;

  /// Extra request headers, for example `{'Authorization': 'Bearer x'}`.
  /// Replace them later with `updateHeaders()` when a token rotates.
  final Map<String, String> headers;

  /// Minimum movement in metres since the last upload that triggers the
  /// next upload. This is the only upload trigger besides the one fix after
  /// `start()` / reconnect: a device that doesn't move sends nothing. The
  /// default of 300 m is coarse enough to be served by Wi-Fi or cell
  /// positioning, so the GPS can stay off.
  final int distanceFilterMeters;

  /// Android only: the OS computes a location at most every
  /// `minIntervalMinutes / 2` (doubled under battery saver), which bounds
  /// how often a moving device can upload. It is *not* an upload timer:
  /// uploads are distance-only, so a stationary device sends nothing and the
  /// backend should treat "no update" as "still where it was last seen".
  /// iOS ignores it; significant-change monitoring has no frequency setting.
  final int minIntervalMinutes;

  /// Title of the Android foreground-service notification. Android requires
  /// this notification while tracking in the background. iOS ignores it.
  final String notificationTitle;

  /// Body text of the Android foreground-service notification.
  final String notificationText;

  /// Whether [uploadUrl] is an absolute `https` URL with a host.
  bool get hasValidUploadUrl {
    final uri = Uri.tryParse(uploadUrl);
    return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty;
  }

  /// Wire format for the `configure` method-channel call.
  Map<String, dynamic> toMap() => {
    'uploadUrl': uploadUrl,
    'headers': Map<String, String>.of(headers),
    'distanceFilterMeters': distanceFilterMeters,
    'minIntervalMinutes': minIntervalMinutes,
    'notificationTitle': notificationTitle,
    'notificationText': notificationText,
  };

  @override
  String toString() =>
      'TrackerConfig(uploadUrl: $uploadUrl, headers: ${headers.keys.toList()}, '
      'distance: ${distanceFilterMeters}m, interval: ${minIntervalMinutes}min)';
}
