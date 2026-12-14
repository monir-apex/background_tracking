import CoreLocation
import UIKit

// CoreLocation helpers. These use only Apple frameworks, with no third-party
// code.
//
// - LocationEngine: background tracking via significant-change monitoring.
// - Throttle: the upload decision from CLAUDE.md §4.
// - LocationPermission: the permission flow.
// - OneShotLocator: a single fix, for getCurrentLocation() and for the
//   reconnect fix.

/// Accuracy sent when a fix has none (`horizontalAccuracy < 0`). It is above
/// the 1000 m junk filter, so such a fix is never uploaded.
let unknownAccuracy = 10_000.0

extension CLLocation {
  /// Wire format shared by `getCurrentLocation` and the locations
  /// EventChannel. The timestamp is UTC epoch milliseconds, the same as on
  /// Android.
  var trackerMap: [String: Any] {
    [
      "lat": coordinate.latitude,
      "lng": coordinate.longitude,
      "accuracy": horizontalAccuracy >= 0 ? horizontalAccuracy : unknownAccuracy,
      "timestamp": Int64((timestamp.timeIntervalSince1970 * 1000).rounded()),
    ]
  }
}

/// Maps CoreLocation authorization to `TrackerPermission` wire names.
enum TrackerPermissionName {
  static func from(_ status: CLAuthorizationStatus) -> String {
    switch status {
    case .authorizedAlways: return "always"
    case .authorizedWhenInUse: return "whileInUse"
    // iOS never prompts again after a denial; only Settings can change it.
    case .denied: return "permanentlyDenied"
    case .restricted: return "restricted"
    case .notDetermined: return "denied"
    @unknown default: return "denied"
    }
  }
}

func authorizationStatus(of manager: CLLocationManager) -> CLAuthorizationStatus {
  if #available(iOS 14.0, *) {
    return manager.authorizationStatus
  }
  return CLLocationManager.authorizationStatus()
}

/// Runs the step-wise iOS permission flow and reports the result.
///
/// - `.notDetermined`: `requestWhenInUseAuthorization()`.
/// - `.authorizedWhenInUse`: `requestAlwaysAuthorization()`, the one-time
///   upgrade prompt.
/// - Anything else: no prompt is possible, so report the status now.
///
/// The awkward part is that iOS gives no callback when it decides not to
/// show a prompt. That happens when the Always upgrade was already offered
/// once, or when the user picks "Keep Only While Using", which leaves the
/// status unchanged. So the flow resolves on whichever comes first:
/// 1. an authorization change, or
/// 2. the app becoming active again after the system alert covered it, or
/// 3. a short timer, if the app never resigned active, meaning no alert
///    appeared.
/// Without (2) and (3) the Dart Future could hang forever.
final class LocationPermission: NSObject, CLLocationManagerDelegate {
  private let manager = CLLocationManager()
  private var completion: ((String) -> Void)?
  private var statusAtRequest: CLAuthorizationStatus = .notDetermined
  private var sawResignActive = false
  private var noPromptTimer: Timer?
  private var observers: [NSObjectProtocol] = []

  /// How long to wait for a system alert to appear before concluding that
  /// iOS chose not to show one.
  private static let noPromptGrace: TimeInterval = 1.5

  override init() {
    super.init()
    // Assigning the delegate triggers an immediate callback with the current
    // status. didChange ignores it, because nothing is pending yet.
    manager.delegate = self
  }

  var status: CLAuthorizationStatus { authorizationStatus(of: manager) }

  /// Returns false if a request is already in flight; only one alert can be
  /// shown at a time.
  func request(_ completion: @escaping (String) -> Void) -> Bool {
    guard self.completion == nil else { return false }
    let current = status
    switch current {
    case .notDetermined:
      begin(completion, from: current)
      manager.requestWhenInUseAuthorization()
    case .authorizedWhenInUse:
      begin(completion, from: current)
      manager.requestAlwaysAuthorization()
    default:
      completion(TrackerPermissionName.from(current))
    }
    return true
  }

  private func begin(_ completion: @escaping (String) -> Void, from status: CLAuthorizationStatus) {
    self.completion = completion
    statusAtRequest = status
    sawResignActive = false
    let center = NotificationCenter.default
    observers = [
      center.addObserver(
        forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in
        self?.sawResignActive = true
        self?.noPromptTimer?.invalidate()
      },
      center.addObserver(
        forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in
        guard let self = self, self.sawResignActive else { return }
        // The alert was dismissed. Give the authorization callback a
        // moment to land first; if it does, it finishes the request.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.finish() }
      },
    ]
    noPromptTimer = Timer.scheduledTimer(withTimeInterval: Self.noPromptGrace, repeats: false) {
      [weak self] _ in
      guard let self = self, !self.sawResignActive else { return }
      self.finish()
    }
  }

  private func authorizationChanged() {
    guard completion != nil, status != statusAtRequest else { return }
    finish()
  }

  private func finish() {
    guard let completion = completion else { return }
    self.completion = nil
    noPromptTimer?.invalidate()
    noPromptTimer = nil
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    completion(TrackerPermissionName.from(status))
  }

  // iOS 14+
  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    authorizationChanged()
  }

  // iOS 13. On 14+ only the method above is called when both exist.
  func locationManager(
    _ manager: CLLocationManager, didChangeAuthorization status: CLAuthorizationStatus
  ) {
    authorizationChanged()
  }
}

/// One high-accuracy fix for `getCurrentLocation()`.
///
/// It uses `requestLocation()` with `kCLLocationAccuracyBest`, which turns
/// the GPS on only for this request, and enforces a hard 15 s timeout. On
/// timeout or a transient error it falls back to the manager's cached
/// `location`, or nil, the same as `getLastKnownLocation` on Android.
///
/// Each call owns its own `CLLocationManager`, so concurrent calls and the
/// future background engine never reconfigure each other's accuracy.
final class OneShotLocator: NSObject, CLLocationManagerDelegate {
  enum Failure: Error { case denied }

  private let manager = CLLocationManager()
  private let timeout: TimeInterval
  private let accuracy: CLLocationAccuracy
  private var completion: ((Result<CLLocation?, Failure>) -> Void)?
  private var timer: Timer?

  /// `accuracy` defaults to Best, for the explicit foreground one-shot. The
  /// background reconnect fix passes HundredMeters, which is usually served
  /// by Wi-Fi or cell, so the GPS stays off and the battery-first rule holds.
  init(timeout: TimeInterval = 15, accuracy: CLLocationAccuracy = kCLLocationAccuracyBest) {
    self.timeout = timeout
    self.accuracy = accuracy
    super.init()
  }

  /// Calls `completion` exactly once, on the main thread.
  func start(_ completion: @escaping (Result<CLLocation?, Failure>) -> Void) {
    self.completion = completion
    manager.delegate = self
    manager.desiredAccuracy = accuracy
    manager.requestLocation()
    timer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in
      self?.finish(.success(self?.manager.location))
    }
  }

  /// Stops the radio without calling back, for example when the engine
  /// detaches.
  func cancel() {
    completion = nil
    release()
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    if let loc = locations.last { finish(.success(loc)) }
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    if (error as? CLError)?.code == .denied {
      finish(.failure(.denied))
    } else {
      // .locationUnknown and similar errors are transient. Use the cache
      // rather than fail.
      finish(.success(manager.location))
    }
  }

  private func finish(_ result: Result<CLLocation?, Failure>) {
    guard let completion = completion else { return }
    self.completion = nil
    release()
    completion(result)
  }

  private func release() {
    timer?.invalidate()
    timer = nil
    manager.stopUpdatingLocation()  // This also cancels a pending requestLocation().
    manager.delegate = nil
  }
}

/// The upload decision from CLAUDE.md §4. It is a pure function, so the rule
/// lives in one place and matches Android exactly.
enum Throttle {
  /// Fixes worse than this are cell-tower guesses and would cause false
  /// "moved" uploads.
  static let maxAccuracy: CLLocationAccuracy = 1000

  static func isJunk(_ loc: CLLocation) -> Bool {
    loc.horizontalAccuracy < 0 || loc.horizontalAccuracy > maxAccuracy
  }

  /// Upload only when the device moved at least `distanceFilter` metres
  /// since the last upload. There is deliberately no time-based heartbeat:
  /// a phone that is not moving sends nothing (product decision,
  /// 2026-12-14). `bypass` covers the one fix after start() / reconnect.
  static func shouldUpload(
    _ loc: CLLocation, last: LastUpload?, distanceFilter: Int, bypass: Bool
  ) -> Bool {
    guard !bypass, let last = last else { return true }
    return loc.distance(from: CLLocation(latitude: last.lat, longitude: last.lng))
      >= CLLocationDistance(distanceFilter)
  }
}

/// Background tracking. It is a process-wide singleton because there is one
/// tracker per device, and the instance must exist even when no Flutter
/// engine does, for example after a background relaunch.
///
/// Why significant-change monitoring only: it is driven by cell-tower changes
/// (roughly 500 m or more), costs almost nothing, and is the one location
/// service that relaunches a killed app. Continuous `startUpdatingLocation`
/// would keep the GPS and the app awake, which the battery-first rule
/// forbids.
///
/// The network is not used to pause updates as it is on Android. Significant
/// changes are already cheap, and they are what wakes the app, so when
/// offline the engine only skips uploads.
///
/// Everything runs on the main thread.
final class LocationEngine: NSObject, CLLocationManagerDelegate {
  static let shared = LocationEngine()

  /// A fix younger than this still counts as "fresh" when the network
  /// returns, so no new fix has to be powered up.
  private static let reconnectFixMaxAge: TimeInterval = 120

  private let store = ConfigStore.shared
  private var manager: CLLocationManager?
  private lazy var network = NetworkMonitor { [weak self] in self?.networkChanged(online: $0) }
  private lazy var uploader = LocationUploader(store: store) { error in
    NearbyTrackerPlugin.errorSink?(error)
  }
  private var reconnectFix: OneShotLocator?
  private var reconnectTask = UIBackgroundTaskIdentifier.invalid

  /// The newest fix seen, even while offline or with network status unknown.
  /// It is reused on reconnect if still fresh. This matters on a background
  /// relaunch, where the waking fix usually arrives before NWPathMonitor has
  /// reported the network at all.
  private var latestFix: CLLocation?

  private(set) var isRunning = false

  /// Low Power Mode used to double the upload interval. Uploads are now
  /// distance-only and significant-change monitoring is already iOS's
  /// lowest-power mode, so the monitor no longer changes behaviour; it is
  /// kept running so a future time-based rule can read it.
  private let power = PowerMonitor()

  /// Starts tracking if the user opted in and still allows Always.
  /// Idempotent. Called at app launch, including background relaunches.
  func resumeIfOptedIn() {
    guard store.optIn, store.config != nil else { return }
    let status = authorizationStatus(of: CLLocationManager())
    guard status == .authorizedAlways else { return }
    start()
  }

  func start() {
    guard !isRunning else { return }
    isRunning = true
    let m = CLLocationManager()
    m.delegate = self
    m.desiredAccuracy = kCLLocationAccuracyHundredMeters
    m.pausesLocationUpdatesAutomatically = true
    // Setting this without the `location` UIBackgroundModes entry raises an
    // exception and crashes the host, so check Info.plist first.
    if Self.hasLocationBackgroundMode {
      m.allowsBackgroundLocationUpdates = true
    } else {
      NSLog("[nearby_tracker] UIBackgroundModes lacks 'location'; background delivery will not work.")
    }
    m.startMonitoringSignificantLocationChanges()
    manager = m
    power.start()
    network.start()
  }

  /// Releases everything: the significant-change subscription (so iOS stops
  /// relaunching the app), the path monitor and any pending fix.
  func stop() {
    guard isRunning else { return }
    isRunning = false
    manager?.stopMonitoringSignificantLocationChanges()
    manager?.delegate = nil
    manager = nil
    network.stop()
    power.stop()
    cancelReconnectFix()
    latestFix = nil
  }

  private static var hasLocationBackgroundMode: Bool {
    let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String]
    return modes?.contains("location") ?? false
  }

  // MARK: Core algorithm (CLAUDE.md §4)

  private func handle(_ loc: CLLocation, bypass: Bool) {
    guard store.optIn, network.isOnline else { return }  // No backlog: offline fixes are dropped.
    guard !Throttle.isJunk(loc), let config = store.config else { return }
    let now = Date()
    if Throttle.shouldUpload(
      loc, last: store.lastUpload, distanceFilter: config.distanceFilterMeters, bypass: bypass)
    {
      uploader.upload(loc, appState: AppState.current)
      // Saved whether or not the upload succeeds. With no retries, a
      // failure just waits for the next qualifying fix.
      store.saveLastUpload(lat: loc.coordinate.latitude, lng: loc.coordinate.longitude, at: now)
    }
    NearbyTrackerPlugin.locationSink?(loc.trackerMap)
  }

  /// Back online: send one fresh fix that skips the throttle. A recent
  /// cached fix is reused when there is one; otherwise one low-power fix is
  /// requested.
  private func networkChanged(online: Bool) {
    guard online else {
      cancelReconnectFix()
      return
    }
    if let fix = latestFix, -fix.timestamp.timeIntervalSinceNow <= Self.reconnectFixMaxAge {
      handle(fix, bypass: true)
    } else {
      requestReconnectFix()
    }
  }

  private func requestReconnectFix() {
    guard reconnectFix == nil else { return }
    let locator = OneShotLocator(accuracy: kCLLocationAccuracyHundredMeters)
    reconnectFix = locator
    // The app may be in the background here. Keep it awake until the fix
    // arrives and the upload has started; the uploader holds its own task.
    reconnectTask = UIApplication.shared.beginBackgroundTask(withName: "nearby_tracker.fix") {
      [weak self] in self?.cancelReconnectFix()
    }
    locator.start { [weak self] outcome in
      guard let self = self else { return }
      self.reconnectFix = nil
      if case .success(let loc?) = outcome {
        self.latestFix = loc
        self.handle(loc, bypass: true)
      }
      self.endReconnectTask()
    }
  }

  private func cancelReconnectFix() {
    reconnectFix?.cancel()
    reconnectFix = nil
    endReconnectTask()
  }

  private func endReconnectTask() {
    if reconnectTask != .invalid {
      UIApplication.shared.endBackgroundTask(reconnectTask)
      reconnectTask = .invalid
    }
  }

  // MARK: CLLocationManagerDelegate

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard let loc = locations.last else { return }
    latestFix = loc
    handle(loc, bypass: false)
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    // .locationUnknown is transient; the next significant change will
    // deliver. .denied means the user revoked access, and the host sees that
    // through permissionStatus().
  }
}
