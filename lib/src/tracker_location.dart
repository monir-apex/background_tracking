/// A single location fix delivered by the tracker.
///
/// The type is immutable and kept minimal. Its fields match the upload
/// payload, so what the host sees on `onLocation` is what the backend
/// receives.
class TrackerLocation {
  /// Creates a fix. [timestamp] is converted to UTC, so equality and
  /// serialisation do not depend on the device time zone.
  TrackerLocation({
    required this.lat,
    required this.lng,
    required this.accuracy,
    required DateTime timestamp,
  }) : timestamp = timestamp.toUtc();

  /// Builds a fix from the map native code sends on the locations
  /// EventChannel or as the `getCurrentLocation` result.
  ///
  /// `timestamp` may be epoch milliseconds (`int`), which is what native code
  /// sends because it is cheap and exact, or an ISO-8601 string, which is what
  /// [toJson] produces. Accepting both lets a stored or forwarded payload be
  /// read back unchanged.
  factory TrackerLocation.fromMap(Map<dynamic, dynamic> map) {
    final ts = map['timestamp'];
    final DateTime timestamp;
    if (ts is int) {
      timestamp = DateTime.fromMillisecondsSinceEpoch(ts, isUtc: true);
    } else if (ts is String) {
      timestamp = DateTime.parse(ts);
    } else {
      throw FormatException('Invalid TrackerLocation timestamp: $ts');
    }
    return TrackerLocation(
      lat: (map['lat'] as num).toDouble(),
      lng: (map['lng'] as num).toDouble(),
      accuracy: (map['accuracy'] as num).toDouble(),
      timestamp: timestamp,
    );
  }

  /// Latitude in degrees (WGS84).
  final double lat;

  /// Longitude in degrees (WGS84).
  final double lng;

  /// Horizontal accuracy radius in metres. Larger values mean a less
  /// precise fix.
  final double accuracy;

  /// When the fix was taken, always in UTC.
  final DateTime timestamp;

  /// The JSON shape used in the upload request, without `platform`, which
  /// native code adds. The timestamp is ISO-8601 UTC with a `Z` suffix.
  Map<String, dynamic> toJson() => {
    'lat': lat,
    'lng': lng,
    'accuracy': accuracy,
    'timestamp': timestamp.toIso8601String(),
  };

  @override
  bool operator ==(Object other) =>
      other is TrackerLocation &&
      other.lat == lat &&
      other.lng == lng &&
      other.accuracy == accuracy &&
      other.timestamp == timestamp;

  @override
  int get hashCode => Object.hash(lat, lng, accuracy, timestamp);

  @override
  String toString() =>
      'TrackerLocation($lat, $lng, ±${accuracy}m @ ${timestamp.toIso8601String()})';
}
