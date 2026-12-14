import Foundation

/// Tracks Low Power Mode.
///
/// When the user turns on Low Power Mode they are asking apps to do less, so
/// the upload interval doubles (CLAUDE.md §4), the same as battery saver on
/// Android.
///
/// Unlike Android, there is nothing to re-subscribe: significant-change
/// monitoring takes no interval, so only the throttle uses this value.
/// `NSProcessInfoPowerStateDidChange` is still observed so that `onChange`
/// lets the engine react, and so the cached value never goes stale.
///
/// The notification can be posted on any thread. The value is updated on
/// main, where the engine reads it.
final class PowerMonitor {
  private let onChange: (Bool) -> Void
  private var observer: NSObjectProtocol?

  /// Current state. Read live from ProcessInfo until `start()`, then cached.
  private(set) var isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled

  init(onChange: @escaping (Bool) -> Void = { _ in }) {
    self.onChange = onChange
  }

  func start() {
    guard observer == nil else { return }
    isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    observer = NotificationCenter.default.addObserver(
      forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
    ) { [weak self] _ in
      guard let self = self else { return }
      let now = ProcessInfo.processInfo.isLowPowerModeEnabled
      guard now != self.isLowPowerMode else { return }
      self.isLowPowerMode = now
      self.onChange(now)
    }
  }

  func stop() {
    if let observer = observer { NotificationCenter.default.removeObserver(observer) }
    observer = nil
  }
}
