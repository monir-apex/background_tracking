import CoreLocation
import Flutter
import UIKit

/// Flutter entry point on iOS.
///
/// This class only bridges channels. Tracking lives in `LocationEngine.shared`,
/// which uploads without any Dart code running.
///
/// ## Relaunch after the app is killed
/// iOS relaunches a terminated app in the background when a significant
/// location change occurs. Tracking has to be restarted during that launch,
/// or the update is lost. The spec put the restart in `register(with:)`, and
/// that is still done here, but it is not enough on its own. With Flutter's
/// UIScene app template, plugins are registered only when a scene's
/// `FlutterViewController` creates the engine, and a background location
/// launch connects no scene. So hosts must also call
/// `NearbyTrackerPlugin.resumeTrackingIfNeeded()` from
/// `application(_:didFinishLaunchingWithOptions:)`.
public class NearbyTrackerPlugin: NSObject, FlutterPlugin {
  static let methodChannelName = "com.eo.nearby_tracker/methods"
  static let locationChannelName = "com.eo.nearby_tracker/locations"
  static let errorChannelName = "com.eo.nearby_tracker/errors"

  /// Sinks for the currently attached engine, if any. Native code checks them
  /// for `nil` before emitting, because there may be no listener in the
  /// background.
  static var locationSink: FlutterEventSink?
  static var errorSink: FlutterEventSink?

  /// Created lazily so a plugin registered at a background relaunch does not
  /// allocate a permission manager it will never use.
  private lazy var permission = LocationPermission()

  /// In-flight one-shot fixes. They are retained here because
  /// CLLocationManager stops delivering once it is deallocated.
  private var oneShots: [ObjectIdentifier: OneShotLocator] = [:]

  /// Restarts background tracking if the user opted in. Call it from your
  /// AppDelegate's `application(_:didFinishLaunchingWithOptions:)`; see the
  /// class docs for why. It is idempotent and safe to call on every launch.
  @objc public static func resumeTrackingIfNeeded() {
    if Thread.isMainThread {
      LocationEngine.shared.resumeIfOptedIn()
    } else {
      DispatchQueue.main.async { LocationEngine.shared.resumeIfOptedIn() }
    }
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    resumeTrackingIfNeeded()  // Covers non-scene apps and hosts that forgot the AppDelegate hook.
    AppState.engineAttached()

    let messenger = registrar.messenger()
    let instance = NearbyTrackerPlugin()

    let methods = FlutterMethodChannel(name: methodChannelName, binaryMessenger: messenger)
    registrar.addMethodCallDelegate(instance, channel: methods)

    FlutterEventChannel(name: locationChannelName, binaryMessenger: messenger)
      .setStreamHandler(SinkHandler { locationSink = $0 })
    FlutterEventChannel(name: errorChannelName, binaryMessenger: messenger)
      .setStreamHandler(SinkHandler { errorSink = $0 })
  }

  public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    AppState.engineDetached()
    oneShots.values.forEach { $0.cancel() }
    oneShots.removeAll()
    Self.locationSink = nil
    Self.errorSink = nil
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "permissionStatus":
      result(TrackerPermissionName.from(permission.status))
    case "requestPermission":
      let accepted = permission.request { result($0) }
      if !accepted {
        result(
          FlutterError(
            code: "REQUEST_IN_PROGRESS", message: "A permission request is already showing",
            details: nil))
      }
    case "openAppSettings":
      openAppSettings()
      result(nil)
    case "openBatteryOptimizationSettings":
      result(nil)  // iOS has no per-app battery optimisation; Low Power Mode is global.
    case "getCurrentLocation":
      getCurrentLocation(result)
    case "configure":
      configure(call.arguments as? [String: Any], result)
    case "updateHeaders":
      let args = call.arguments as? [String: Any]
      ConfigStore.shared.headers = Self.headers(from: args?["headers"])
      result(nil)
    case "start":
      start(result)
    case "stop":
      // Opt out first, so a relaunch racing with this sees the flag.
      ConfigStore.shared.optIn = false
      ConfigStore.shared.clearLastUpload()
      LocationEngine.shared.stop()
      result(nil)
    case "isRunning":
      result(ConfigStore.shared.optIn && LocationEngine.shared.isRunning)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func headers(from raw: Any?) -> [String: String] {
    guard let map = raw as? [AnyHashable: Any] else { return [:] }
    var out: [String: String] = [:]
    for (k, v) in map {
      if let k = k as? String, let v = v as? String { out[k] = v }
    }
    return out
  }

  private func configure(_ args: [String: Any]?, _ result: FlutterResult) {
    guard let args = args, let config = StoredConfig.from(args: args) else {
      result(
        FlutterError(
          code: "INVALID_CONFIG",
          message: "uploadUrl must be https; distance and interval must be > 0", details: nil))
      return
    }
    let store = ConfigStore.shared
    store.config = config
    store.headers = Self.headers(from: args["headers"])
    // Nothing to refresh on a running engine: significant-change monitoring
    // takes no parameters, and the throttle reads the config on every fix.
    result(nil)
  }

  /// Fails fast in the foreground, where the host can show UI. Only Always
  /// lets significant-change monitoring relaunch a killed app, so
  /// `whileInUse` is not enough.
  private func start(_ result: FlutterResult) {
    let store = ConfigStore.shared
    guard store.config != nil else {
      result(FlutterError(code: "NOT_CONFIGURED", message: "Call configure() before start()", details: nil))
      return
    }
    guard permission.status == .authorizedAlways else {
      result(
        FlutterError(
          code: "NO_PERMISSION", message: "\"Always\" location permission required", details: nil))
      return
    }
    store.optIn = true
    LocationEngine.shared.start()
    result(nil)
  }

  private func openAppSettings() {
    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
    UIApplication.shared.open(url)
  }

  private func getCurrentLocation(_ result: @escaping FlutterResult) {
    let status = permission.status
    guard status == .authorizedWhenInUse || status == .authorizedAlways else {
      result(
        FlutterError(code: "NO_PERMISSION", message: "Location permission not granted", details: nil))
      return
    }
    // locationServicesEnabled() can block, and iOS 16+ warns when it is
    // called on the main thread, so check it in the background.
    DispatchQueue.global(qos: .userInitiated).async {
      let enabled = CLLocationManager.locationServicesEnabled()
      DispatchQueue.main.async {
        guard enabled else {
          result(
            FlutterError(
              code: "LOCATION_DISABLED", message: "Location services are turned off", details: nil))
          return
        }
        let locator = OneShotLocator()
        let key = ObjectIdentifier(locator)
        self.oneShots[key] = locator
        locator.start { outcome in
          self.oneShots[key] = nil
          switch outcome {
          case .success(let loc):
            result(loc?.trackerMap)
          case .failure:
            result(
              FlutterError(
                code: "NO_PERMISSION", message: "Location permission was revoked", details: nil))
          }
        }
      }
    }
  }
}

/// Hands the sink to `assign` on listen and clears it on cancel.
private final class SinkHandler: NSObject, FlutterStreamHandler {
  private let assign: (FlutterEventSink?) -> Void

  init(_ assign: @escaping (FlutterEventSink?) -> Void) {
    self.assign = assign
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink)
    -> FlutterError?
  {
    assign(events)
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    assign(nil)
    return nil
  }
}
