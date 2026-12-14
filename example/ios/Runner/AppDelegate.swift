import Flutter
import UIKit
import nearby_tracker

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // When iOS relaunches the app in the background for a significant
    // location change, no scene connects, so no Flutter engine is created
    // and plugins are never registered. Restart tracking here, natively.
    NearbyTrackerPlugin.resumeTrackingIfNeeded()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }
}
