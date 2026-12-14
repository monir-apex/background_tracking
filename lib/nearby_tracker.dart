/// Battery-efficient background location tracking that uploads directly
/// from native code to a configurable HTTP endpoint.
///
/// Only the public API is exported. The platform interface and the channel
/// helpers stay internal so they can change without breaking host apps.
library;

export 'src/nearby_tracker.dart' show NearbyTracker;
export 'src/tracker_config.dart' show TrackerConfig;
export 'src/tracker_exception.dart' show TrackerException;
export 'src/tracker_location.dart' show TrackerLocation;
export 'src/tracker_permission.dart' show TrackerPermission;
