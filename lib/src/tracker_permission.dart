/// The location permission level granted to the app, normalised across
/// Android and iOS.
///
/// The names are the wire format: native code returns `name` strings
/// (for example `"whileInUse"`) over the method channel.
enum TrackerPermission {
  /// Not granted yet. The app may still ask.
  denied,

  /// Granted only while the app is in the foreground. That is enough for
  /// `getCurrentLocation()` but not for background tracking. On Android 11+
  /// the user has to choose "Allow all the time" in system settings
  /// (`openAppSettings()`).
  whileInUse,

  /// Granted in the background. This is required for `start()`.
  always,

  /// Denied in a way the OS will not prompt for again. The only path forward
  /// is `openAppSettings()`.
  permanentlyDenied,

  /// Blocked by policy (parental controls or MDM on iOS). The user cannot
  /// change it.
  restricted;

  /// Whether background tracking may start with this permission.
  bool get allowsBackground => this == always;

  /// Whether a foreground one-shot fix is possible with this permission.
  bool get allowsForeground => this == always || this == whileInUse;
}

/// Parses the wire name sent by native code.
///
/// `null` or an unknown value maps to [TrackerPermission.denied]. Treating
/// an unexpected answer as "not granted" fails safe: the host will ask again
/// instead of assuming access it may not have.
TrackerPermission trackerPermissionFromName(Object? name) {
  for (final p in TrackerPermission.values) {
    if (p.name == name) return p;
  }
  return TrackerPermission.denied;
}
