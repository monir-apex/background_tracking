import Flutter
import UIKit
import XCTest

@testable import nearby_tracker

/// Smoke test: P1 native stubs answer nil for contract methods and
/// NotImplemented for anything else.
class RunnerTests: XCTestCase {

  func testStubReturnsNil() {
    let plugin = NearbyTrackerPlugin()
    let call = FlutterMethodCall(methodName: "isRunning", arguments: nil)
    let done = expectation(description: "result called")
    plugin.handle(call) { result in
      XCTAssertNil(result)
      done.fulfill()
    }
    waitForExpectations(timeout: 1)
  }

  func testUnknownMethodNotImplemented() {
    let plugin = NearbyTrackerPlugin()
    let call = FlutterMethodCall(methodName: "bogus", arguments: nil)
    let done = expectation(description: "result called")
    plugin.handle(call) { result in
      XCTAssertTrue((result as AnyObject) === (FlutterMethodNotImplemented as AnyObject))
      done.fulfill()
    }
    waitForExpectations(timeout: 1)
  }
}
