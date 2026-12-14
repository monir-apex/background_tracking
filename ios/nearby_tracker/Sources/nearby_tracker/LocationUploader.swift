import CoreLocation
import Foundation
import UIKit

/// POSTs one location to the configured endpoint, natively, with no Dart
/// involved.
///
/// - Each request is wrapped in `beginBackgroundTask`/`endBackgroundTask`.
///   After a significant-change wake iOS gives the app only about 10 s
///   before suspending it again. The background task buys up to about 30 s,
///   enough for the 20 s request timeout.
/// - It uses an ephemeral session, so no cookies or cache are written to
///   disk for a location payload.
/// - There is no retry and no queue, by design. If an upload fails, the next
///   qualifying fix tries again.
/// - Failures are reported via `onError` on main: "UNAUTHORIZED" for HTTP
///   401 (the host should call `updateHeaders`), "HTTP <code>" for other
///   non-2xx responses, and "NETWORK_ERROR: ..." for transport failures.
final class LocationUploader {
  private let store: ConfigStore
  private let onError: (String) -> Void
  private let session: URLSession

  private static let timeout: TimeInterval = 20
  private static let iso: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]  // "2026-12-13T10:00:00Z"
    return f
  }()

  init(store: ConfigStore, onError: @escaping (String) -> Void) {
    self.store = store
    self.onError = onError
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = Self.timeout
    config.timeoutIntervalForResource = Self.timeout
    config.waitsForConnectivity = false  // Fail fast; the next fix retries.
    session = URLSession(configuration: config)
  }

  /// Must be called on main. `appState` is "foreground", "background" or
  /// "killed"; see `AppState`.
  func upload(_ loc: CLLocation, appState: String) {
    guard let config = store.config else { return }
    var request = URLRequest(url: config.uploadUrl, timeoutInterval: Self.timeout)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    // Read now, so a token refreshed with updateHeaders() is used right away.
    store.headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
    let body: [String: Any] = [
      "lat": loc.coordinate.latitude,
      "lng": loc.coordinate.longitude,
      "accuracy": loc.horizontalAccuracy >= 0 ? loc.horizontalAccuracy : unknownAccuracy,
      "timestamp": Self.iso.string(from: loc.timestamp),
      "platform": "ios",
      "app_state": appState,
      "device": DeviceInfo.model,
      "os_version": DeviceInfo.osVersion,
    ]
    request.httpBody = try? JSONSerialization.data(withJSONObject: body)

    let app = UIApplication.shared
    var bgTask = UIBackgroundTaskIdentifier.invalid
    let endBackgroundTask = {
      if bgTask != .invalid {
        app.endBackgroundTask(bgTask)
        bgTask = .invalid
      }
    }
    let task = session.dataTask(with: request) { [onError] _, response, error in
      DispatchQueue.main.async {
        if let error = error {
          onError("NETWORK_ERROR: \(error.localizedDescription)")
        } else if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
          onError(http.statusCode == 401 ? "UNAUTHORIZED" : "HTTP \(http.statusCode)")
        }
        endBackgroundTask()
      }
    }
    bgTask = app.beginBackgroundTask(withName: "nearby_tracker.upload") {
      // Out of background time: give up on this upload rather than let iOS
      // kill the app.
      task.cancel()
      endBackgroundTask()
    }
    task.resume()
  }
}
