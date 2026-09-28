import AppKit
import XCTest
@testable import DewCore

/// Chromium's re-dispatch of an unhandled key-down (Chrome-created tabs typed every character twice).
@MainActor
final class ChromiumKeyRedispatchTests: XCTestCase {
  /// Stands in for a Chromium command-dispatching window (`BrowserNativeWidgetWindow`, `CefNSWindow`).
  private final class FakeChromeWindow: NSWindow {
    @objc func commandDispatcher() -> AnyObject? { nil }
  }

  private func window(_ type: NSWindow.Type) -> NSWindow {
    type.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless], backing: .buffered, defer: true)
  }

  func testRecognisesChromiumWindows() {
    XCTAssertTrue(ChromiumKeyRedispatch.isCommandDispatchingWindow(window(FakeChromeWindow.self)))
    XCTAssertFalse(ChromiumKeyRedispatch.isCommandDispatchingWindow(window(NSWindow.self)))
  }

  func testRedispatchOfADeliveredKeyToAChromeWindowIsRecognised() {
    let chrome = window(FakeChromeWindow.self), dew = window(NSWindow.self)
    XCTAssertTrue(ChromiumKeyRedispatch.isRedispatch(type: .keyDown, eventWindow: chrome, keyWindow: dew, alreadyDelivered: true))
    XCTAssertTrue(ChromiumKeyRedispatch.isRedispatch(type: .keyUp, eventWindow: chrome, keyWindow: dew, alreadyDelivered: true))
    XCTAssertTrue(ChromiumKeyRedispatch.isRedispatch(type: .keyDown, eventWindow: chrome, keyWindow: nil, alreadyDelivered: true))
  }

  func testOtherKeyEventsAreDispatched() {
    let chrome = window(FakeChromeWindow.self), dew = window(NSWindow.self)
    XCTAssertFalse(ChromiumKeyRedispatch.isRedispatch(type: .keyDown, eventWindow: chrome, keyWindow: dew, alreadyDelivered: false),
                   "a key the pipeline never delivered")
    XCTAssertFalse(ChromiumKeyRedispatch.isRedispatch(type: .keyDown, eventWindow: dew, keyWindow: dew, alreadyDelivered: true),
                   "addressed to a Dew window")
    XCTAssertFalse(ChromiumKeyRedispatch.isRedispatch(type: .keyDown, eventWindow: chrome, keyWindow: chrome, alreadyDelivered: true),
                   "a key Chromium window (DevTools) gets its own keys")
    XCTAssertFalse(ChromiumKeyRedispatch.isRedispatch(type: .flagsChanged, eventWindow: chrome, keyWindow: dew, alreadyDelivered: true))
    XCTAssertFalse(ChromiumKeyRedispatch.isRedispatch(type: .keyDown, eventWindow: nil, keyWindow: dew, alreadyDelivered: true))
  }
}
