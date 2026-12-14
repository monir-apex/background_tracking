import Foundation
import Network

/// Reports whether a usable network path exists (`path.status == .satisfied`)
/// and calls `onChange` only when that answer flips.
///
/// Only transitions are reported. A Wi-Fi to cellular handover while staying
/// online is not a reconnect, so it does not trigger another "fresh fix"
/// upload.
///
/// `NWPathMonitor` delivers on its own queue. Updates are hopped to main so
/// all engine state stays single-threaded.
final class NetworkMonitor {
  private let onChange: (Bool) -> Void
  private let queue = DispatchQueue(label: "com.eo.nearby_tracker.network")
  private var monitor: NWPathMonitor?

  /// False until the first path update arrives, so status is unknown
  /// right after start.
  private(set) var isOnline = false

  init(onChange: @escaping (Bool) -> Void) {
    self.onChange = onChange
  }

  func start() {
    guard monitor == nil else { return }
    let m = NWPathMonitor()
    m.pathUpdateHandler = { [weak self] path in
      let online = path.status == .satisfied
      DispatchQueue.main.async { self?.publish(online, from: m) }
    }
    monitor = m
    m.start(queue: queue)
  }

  func stop() {
    monitor?.cancel()
    monitor = nil
    isOnline = false
  }

  private func publish(_ online: Bool, from source: NWPathMonitor) {
    // Ignore updates from a monitor that was already stopped or replaced.
    guard source === monitor, online != isOnline else { return }
    isOnline = online
    onChange(online)
  }
}
