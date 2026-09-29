import JavaScriptCore
import XCTest
@testable import DewCore

/// Advanced › "Notifications — From webpages": which pages drop their
/// notifications.
@MainActor
final class WebNotificationFilterTests: XCTestCase {
  func testWhoIsMuted() {
    XCTAssertFalse(WebNotificationFilter.isMuted(.all, inCurrentWorkspace: false))
    XCTAssertFalse(WebNotificationFilter.isMuted(.currentWorkspace, inCurrentWorkspace: true))
    XCTAssertTrue(WebNotificationFilter.isMuted(.currentWorkspace, inCurrentWorkspace: false))
    XCTAssertTrue(WebNotificationFilter.isMuted(.none, inCurrentWorkspace: true))
  }

  func testOnlyChangesAreSent() {
    let muting = WebNotificationMuting()
    let a = UUID(), b = UUID()
    let pages = [WebNotificationMuting.Page(tabID: a, inCurrentWorkspace: true), .init(tabID: b, inCurrentWorkspace: false)]
    XCTAssertTrue(muting.updates(for: pages, setting: .all).isEmpty, "pages start unmuted: nothing to send by default")
    let current = muting.updates(for: pages, setting: .currentWorkspace)
    XCTAssertEqual(current.map(\.tabID), [b])
    XCTAssertEqual(current.map(\.muted), [true])
    XCTAssertTrue(muting.updates(for: pages, setting: .currentWorkspace).isEmpty, "already sent")
    // Switch workspace: a leaves, b becomes current.
    let switched = [WebNotificationMuting.Page(tabID: a, inCurrentWorkspace: false), .init(tabID: b, inCurrentWorkspace: true)]
    let after = muting.updates(for: switched, setting: .currentWorkspace)
    XCTAssertEqual(Dictionary(uniqueKeysWithValues: after.map { ($0.tabID, $0.muted) }), [a: true, b: false])
    // b loads a new document: it starts unmuted, nothing to send while it stays current.
    muting.documentChanged(b)
    XCTAssertTrue(muting.updates(for: switched, setting: .currentWorkspace).isEmpty)
    let never = muting.updates(for: switched, setting: .none)
    XCTAssertEqual(never.map(\.tabID), [b], "Never mutes the current workspace's pages too")
  }

  func testPageScriptParsesAndTargetsBothNotificationAPIs() {
    let source = WebNotificationFilter.userScript.source
    XCTAssertTrue(source.contains("new Proxy(Native"))
    XCTAssertTrue(source.contains("Registration.prototype.showNotification"))
    XCTAssertTrue(source.contains(WebNotificationFilter.messageName))
    XCTAssertEqual(WebNotificationFilter.userScript.injectionTime, .documentStart)
    // Valid JavaScript, and harmless where neither API exists.
    let context = JSContext()!
    context.evaluateScript("var window = this;")
    context.evaluateScript(source)
    XCTAssertNil(context.exception, context.exception?.toString() ?? "")
    XCTAssertTrue(WebNotificationFilter.muteScript(true).hasPrefix("window.__dewNotificationsMuted = true;"))
  }

  /// Blink installs `window.Notification` again after the document-start script (on screen: a muted page's
  /// `new Notification` was the native one and nothing was reported). Muting re-applies the wrapper.
  func testMutingReappliesTheWrapperAfterNotificationIsReinstalled() {
    let context = JSContext()!
    context.evaluateScript("""
      var window = this; var shown = 0, reported = 0;
      window.EventTarget = function () {};
      window.dew = { postMessage: function (name) { if (name === '\(WebNotificationFilter.messageName)') reported++; } };
      var document = { addEventListener: function () {} };
      window.Notification = function Notification(title) { shown++; this.title = title; };
      """)
    context.evaluateScript(WebNotificationFilter.userScript.source)
    context.evaluateScript("window.Notification = function Notification(title) { shown++; this.title = title; };")   // Blink's reinstall
    context.evaluateScript(WebNotificationFilter.muteScript(true))
    context.evaluateScript("new Notification('dropped');")
    XCTAssertNil(context.exception, context.exception?.toString() ?? "")
    XCTAssertEqual(context.evaluateScript("shown")?.toInt32(), 0, "a muted page's notification is dropped")
    XCTAssertEqual(context.evaluateScript("reported")?.toInt32(), 1, "and reported to the app")
    context.evaluateScript(WebNotificationFilter.muteScript(false))
    context.evaluateScript("var n = new Notification('shown');")
    XCTAssertEqual(context.evaluateScript("shown")?.toInt32(), 1, "unmuted, it shows")
    XCTAssertEqual(context.evaluateScript("n.title")?.toString(), "shown")
    context.evaluateScript(WebNotificationFilter.userScript.source)   // runs again (another script context): no double wrap
    context.evaluateScript(WebNotificationFilter.muteScript(true))
    context.evaluateScript("new Notification('dropped again');")
    XCTAssertEqual(context.evaluateScript("reported")?.toInt32(), 2)
  }
}
