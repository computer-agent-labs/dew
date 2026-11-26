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
    XCTAssertFalse(muting.hasMutedPages)
    let current = muting.updates(for: pages, setting: .currentWorkspace)
    XCTAssertEqual(current.map(\.tabID), [b])
    XCTAssertEqual(current.map(\.muted), [true])
    XCTAssertTrue(muting.hasMutedPages)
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

  /// Same-origin iframes loaded while unmuted must still be wrapped when the page is later muted, without breaking on
  /// cross-origin frames that throw when accessed.
  func testMutingWalksExistingSameOriginIframesAndSkipsCrossOriginFrames() {
    let context = JSContext()!
    context.evaluateScript("""
      var window = this; var topShown = 0, childShown = 0, reported = 0;
      window.top = window;
      window.EventTarget = function () {};
      window.dew = { postMessage: function (name) { if (name === '\(WebNotificationFilter.messageName)') reported++; } };
      var document = { readyState: 'complete', addEventListener: function () {} };
      window.Notification = function Notification(title) { topShown++; this.title = title; };
      var child = {
        top: window,
        EventTarget: window.EventTarget,
        dew: window.dew,
        document: { readyState: 'complete', addEventListener: function () {} },
        Notification: function ChildNotification(title) { childShown++; this.title = title; },
        frames: []
      };
      var crossOrigin = {};
      Object.defineProperty(crossOrigin, '__dewNotificationsMuted', { set: function () { throw new Error('SecurityError'); } });
      Object.defineProperty(crossOrigin, 'frames', { get: function () { throw new Error('SecurityError'); } });
      window.frames = [crossOrigin, child];
      """)
    context.evaluateScript(WebNotificationFilter.userScript.source)
    // Unmuted at load: child iframe was never wrapped yet; notifications pass through.
    context.evaluateScript("new child.Notification('before-mute');")
    XCTAssertEqual(context.evaluateScript("childShown")?.toInt32(), 1)
    // Muting top walks accessible child frames and installs the wrapper on child.
    context.evaluateScript(WebNotificationFilter.muteScript(true))
    context.evaluateScript("new child.Notification('muted-in-child');")
    XCTAssertNil(context.exception, context.exception?.toString() ?? "")
    XCTAssertEqual(context.evaluateScript("childShown")?.toInt32(), 1, "child notification is dropped while muted")
    XCTAssertEqual(context.evaluateScript("reported")?.toInt32(), 1, "child drop is reported")
    // Unmuting restores child notifications too.
    context.evaluateScript(WebNotificationFilter.muteScript(false))
    context.evaluateScript("var cn = new child.Notification('after-unmute');")
    XCTAssertEqual(context.evaluateScript("childShown")?.toInt32(), 2)
    XCTAssertEqual(context.evaluateScript("cn.title")?.toString(), "after-unmute")
  }

  /// Switching from `.all` (where `userScript` is skipped) to a muted setting bootstraps the filter inline via `muteScript(true)`.
  func testMuteScriptBootstrapsFilterWithoutPriorDocumentStartScript() {
    let context = JSContext()!
    context.evaluateScript("""
      var window = this; var topShown = 0, childShown = 0, reported = 0;
      window.top = window;
      window.EventTarget = function () {};
      window.dew = { postMessage: function (name) { if (name === '\(WebNotificationFilter.messageName)') reported++; } };
      var document = { readyState: 'complete', addEventListener: function () {} };
      window.Notification = function Notification(title) { topShown++; this.title = title; };
      var child = {
        top: window,
        EventTarget: window.EventTarget,
        dew: window.dew,
        document: { readyState: 'complete', addEventListener: function () {} },
        Notification: function ChildNotification(title) { childShown++; this.title = title; },
        frames: []
      };
      window.frames = [child];
      """)
    context.evaluateScript(WebNotificationFilter.muteScript(true))
    context.evaluateScript("new window.Notification('top'); new child.Notification('child');")
    XCTAssertNil(context.exception, context.exception?.toString() ?? "")
    XCTAssertEqual(context.evaluateScript("topShown")?.toInt32(), 0)
    XCTAssertEqual(context.evaluateScript("childShown")?.toInt32(), 0)
    XCTAssertEqual(context.evaluateScript("reported")?.toInt32(), 2)
    context.evaluateScript(WebNotificationFilter.muteScript(false))
    context.evaluateScript("new window.Notification('top-ok'); new child.Notification('child-ok');")
    XCTAssertEqual(context.evaluateScript("topShown")?.toInt32(), 1)
    XCTAssertEqual(context.evaluateScript("childShown")?.toInt32(), 1)
  }
}
