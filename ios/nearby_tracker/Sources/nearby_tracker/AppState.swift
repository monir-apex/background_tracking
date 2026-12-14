import UIKit

/// What the host app's UI is doing when a location is uploaded, sent as
/// `app_state`:
///
/// - "foreground": a Flutter engine is attached and the app is active or
///   inactive (on screen, maybe with Control Center pulled down).
/// - "background": an engine is attached but the app is in the background.
/// - "killed": no engine registered this plugin. iOS relaunched the
///   terminated app in the background for a significant-change event. With
///   the UIScene template no scene connects on such a launch, so no engine
///   is created and only `LocationEngine` (started from
///   `resumeTrackingIfNeeded`) is running.
///
/// Main thread only, which is where CLLocationManager delegates run.
enum AppState {
  private static var attachedEngines = 0

  static func engineAttached() { attachedEngines += 1 }
  static func engineDetached() { attachedEngines = max(0, attachedEngines - 1) }

  static var current: String {
    if attachedEngines == 0 { return "killed" }
    return UIApplication.shared.applicationState == .background ? "background" : "foreground"
  }
}

/// Device details sent with each upload so the backend can tell devices apart.
enum DeviceInfo {
  /// "iOS 18.2".
  static let osVersion = "iOS \(UIDevice.current.systemVersion)"

  /// A readable name such as "iPhone 14". iOS only exposes the hardware
  /// identifier ("iPhone14,7"), so known identifiers are mapped and anything
  /// newer or unknown is sent as the raw identifier.
  static let model: String = {
    let id = identifier
    return names[id] ?? id
  }()

  private static var identifier: String {
    if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
      return sim
    }
    var info = utsname()
    uname(&info)
    return withUnsafeBytes(of: &info.machine) { raw in
      String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
    }
  }

  private static let names: [String: String] = [
    "iPhone12,1": "iPhone 11", "iPhone12,3": "iPhone 11 Pro",
    "iPhone12,5": "iPhone 11 Pro Max", "iPhone12,8": "iPhone SE (2nd gen)",
    "iPhone13,1": "iPhone 12 mini", "iPhone13,2": "iPhone 12",
    "iPhone13,3": "iPhone 12 Pro", "iPhone13,4": "iPhone 12 Pro Max",
    "iPhone14,4": "iPhone 13 mini", "iPhone14,5": "iPhone 13",
    "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max",
    "iPhone14,6": "iPhone SE (3rd gen)",
    "iPhone14,7": "iPhone 14", "iPhone14,8": "iPhone 14 Plus",
    "iPhone15,2": "iPhone 14 Pro", "iPhone15,3": "iPhone 14 Pro Max",
    "iPhone15,4": "iPhone 15", "iPhone15,5": "iPhone 15 Plus",
    "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max",
    "iPhone17,3": "iPhone 16", "iPhone17,4": "iPhone 16 Plus",
    "iPhone17,1": "iPhone 16 Pro", "iPhone17,2": "iPhone 16 Pro Max",
    "iPhone17,5": "iPhone 16e",
  ]
}
