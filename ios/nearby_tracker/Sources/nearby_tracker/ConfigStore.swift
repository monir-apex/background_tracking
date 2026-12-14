import Foundation
import Security
import UIKit

/// Native copy of Dart's TrackerConfig. The notification fields are
/// Android-only and are not kept here.
struct StoredConfig {
  let uploadUrl: URL
  let distanceFilterMeters: Int
  let minIntervalMinutes: Int

  /// Parses the `configure` arguments (`TrackerConfig.toMap()`). Returns nil
  /// when they are invalid.
  static func from(args: [String: Any]) -> StoredConfig? {
    guard let raw = args["uploadUrl"] as? String,
      let url = URL(string: raw),
      url.scheme?.lowercased() == "https", url.host != nil
    else { return nil }
    let distance = (args["distanceFilterMeters"] as? NSNumber)?.intValue ?? 300
    let interval = (args["minIntervalMinutes"] as? NSNumber)?.intValue ?? 15
    guard distance > 0, interval > 0 else { return nil }
    return StoredConfig(uploadUrl: url, distanceFilterMeters: distance, minIntervalMinutes: interval)
  }
}

struct LastUpload {
  let lat: Double
  let lng: Double
  let at: Date
}

/// Persistent plugin state.
///
/// Everything has to survive the app being killed. When iOS relaunches the
/// app in the background for a significant location change, the engine
/// rebuilds itself from here with no Dart running.
///
/// - Headers, which may hold a bearer token, go in the Keychain with
///   `kSecAttrAccessibleAfterFirstUnlock`. That keeps them encrypted at rest
///   while still readable by a background relaunch on a locked device, once
///   the user has unlocked it since boot.
/// - Everything else goes in a dedicated `UserDefaults` suite, so it never
///   collides with the host's own keys.
final class ConfigStore {
  static let shared = ConfigStore()

  private let defaults = UserDefaults(suiteName: "com.eo.nearby_tracker") ?? .standard

  private enum Key {
    static let installed = "installed"
    static let optIn = "opt_in"
    static let url = "upload_url"
    static let distance = "distance_filter_m"
    static let interval = "min_interval_min"
    static let lastLat = "last_lat"
    static let lastLng = "last_lng"
    static let lastAt = "last_upload_at"
  }

  private init() {
    // Keychain items outlive an app uninstall, but UserDefaults does not. On
    // the first run after a reinstall, drop the stale headers so an old
    // token never leaks into a new install. This only runs when protected
    // data is readable: before the first unlock after boot both stores are
    // unavailable, and the check would misfire.
    if UIApplication.shared.isProtectedDataAvailable, !defaults.bool(forKey: Key.installed) {
      Keychain.delete()
      defaults.set(true, forKey: Key.installed)
    }
  }

  /// The user opted in with `start()` and has not called `stop()`.
  var optIn: Bool {
    get { defaults.bool(forKey: Key.optIn) }
    set { defaults.set(newValue, forKey: Key.optIn) }
  }

  var config: StoredConfig? {
    get {
      guard let raw = defaults.string(forKey: Key.url), let url = URL(string: raw) else { return nil }
      let distance = defaults.integer(forKey: Key.distance)
      let interval = defaults.integer(forKey: Key.interval)
      return StoredConfig(
        uploadUrl: url,
        distanceFilterMeters: distance > 0 ? distance : 300,
        minIntervalMinutes: interval > 0 ? interval : 15)
    }
    set {
      guard let c = newValue else {
        [Key.url, Key.distance, Key.interval].forEach(defaults.removeObject)
        return
      }
      defaults.set(c.uploadUrl.absoluteString, forKey: Key.url)
      defaults.set(c.distanceFilterMeters, forKey: Key.distance)
      defaults.set(c.minIntervalMinutes, forKey: Key.interval)
    }
  }

  /// Upload headers, read for every request, so `updateHeaders` applies
  /// from the next upload.
  var headers: [String: String] {
    get {
      guard let data = Keychain.read(),
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: String]
      else { return [:] }
      return obj
    }
    set {
      if newValue.isEmpty {
        Keychain.delete()
      } else if let data = try? JSONSerialization.data(withJSONObject: newValue) {
        Keychain.write(data)
      }
    }
  }

  var lastUpload: LastUpload? {
    guard defaults.object(forKey: Key.lastAt) != nil else { return nil }
    return LastUpload(
      lat: defaults.double(forKey: Key.lastLat),
      lng: defaults.double(forKey: Key.lastLng),
      at: Date(timeIntervalSince1970: defaults.double(forKey: Key.lastAt)))
  }

  func saveLastUpload(lat: Double, lng: Double, at: Date) {
    defaults.set(lat, forKey: Key.lastLat)
    defaults.set(lng, forKey: Key.lastLng)
    defaults.set(at.timeIntervalSince1970, forKey: Key.lastAt)
  }

  /// Called on `stop()`. Opting out leaves no location on disk, and the next
  /// `start()` uploads immediately.
  func clearLastUpload() {
    [Key.lastLat, Key.lastLng, Key.lastAt].forEach(defaults.removeObject)
  }
}

/// A minimal generic-password wrapper holding one item: the headers JSON.
private enum Keychain {
  private static let base: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "com.eo.nearby_tracker",
    kSecAttrAccount as String: "headers",
  ]

  static func read() -> Data? {
    var query = base
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var out: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess else { return nil }
    return out as? Data
  }

  static func write(_ data: Data) {
    let attrs: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
    ]
    let status = SecItemUpdate(base as CFDictionary, attrs as CFDictionary)
    if status == errSecItemNotFound {
      SecItemAdd(base.merging(attrs) { $1 } as CFDictionary, nil)
    }
  }

  static func delete() {
    SecItemDelete(base as CFDictionary)
  }
}
