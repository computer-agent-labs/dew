#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine
import UserNotifications

// `prompts` with `--system-notifications` on an engine with patch 0038: sites' banners go through
// UNUserNotificationCenter, the center Dew's own notifications use, so usernoted doesn't refuse them once Dew has used
// it ("You can't mix modern clients with legacy clients"). Dew's delegate (`AgentNotifications`) is the center's and
// shares it with Chromium's. Needs this Dew allowed by macOS for the delivery checks.
extension SelfTestRunner {
  /// Patch 0038 hands Chromium's notification delegate to the center's delegate (Dew's) by selector, as it does here:
  /// `respondsToSelector:`, then the call: `-dew_add/removeChromiumNotificationDelegate:` must reach the shared
  /// center. Needs no permission from macOS, so it runs in every `prompts` run.
  func notificationDelegateSelectorChecks() {
    let delegate: NSObject = AgentNotifications.shared
    let sharing = AgentNotifications.shared.sharing
    let before = sharing.chromiumDelegate  // Chromium's, if its notification service runs: put back after
    for prefix in ["dew"] {
      let add = NSSelectorFromString("\(prefix)_addChromiumNotificationDelegate:")
      let remove = NSSelectorFromString("\(prefix)_removeChromiumNotificationDelegate:")
      let answers = delegate.responds(to: add) && delegate.responds(to: remove)
      let standIn = NSObject()
      if answers { _ = delegate.perform(add, with: standIn) }
      let added = sharing.chromiumDelegate === standIn
      if answers { _ = delegate.perform(remove, with: standIn) }
      let removed = sharing.chromiumDelegate == nil
      check("notifications-delegate-selectors-\(prefix)", answers && added && removed,
            "answers=\(answers) added=\(added) removed=\(removed)")
    }
    if let before { sharing.add(before) }
  }

  func siteBannerChecks(_ t: HarnessTab) async {
    guard DewEngineBootstrap.siteNotificationsUseUserNotifications else {
      notes.append("site banners: engine without patch 0038 (NSUserNotificationCenter), not checked")
      return
    }
    let center = UNUserNotificationCenter.current()
    // Dew asked macOS at launch while it hadn't been asked for this Dew (UN never asks by itself), and only then.
    let readAtLaunch = await waitUntil(5) { DewEngineBootstrap.siteNotificationsLaunchStatus != nil }
    let launchStatus = DewEngineBootstrap.siteNotificationsLaunchStatus
    check("notifications-launch-asks-macos-while-undecided",
          readAtLaunch && DewEngineBootstrap.siteNotificationsAskedAtLaunch == (launchStatus == .notDetermined),
          "status at launch=\(launchStatus.map { String($0.rawValue) } ?? "nil") asked=\(DewEngineBootstrap.siteNotificationsAskedAtLaunch)")

    // Dew uses UNUserNotificationCenter first (as Dew Agent does), then a site notifies.
    let status = await center.notificationSettings().authorizationStatus
    notes.append("site banners: Dew allowed by macOS=\(status == .authorized)")
    guard status == .authorized else {
      for name in ["notifications-banner-after-un-use", "notifications-site-click-goes-to-chromium",
                   "notifications-dew-click-stays-dew", "notifications-site-close-removes-it"] {
        envBlocked(name, "macOS hasn't allowed this Dew to notify (status \(status.rawValue))")
      }
      return
    }
    let page = harness.newTab(url: fixture("notifications.html"))
    _ = await waitLoaded(page.handle)
    harness.selectTab(t)  // the page that notifies is in the background: its click must bring it forward
    let title = "Dew self-test banner \(UUID().uuidString.prefix(8))"
    _ = await eval(page.handle, "notify('\(title)', false)")
    var delivered: UNNotification?
    let shown = await waitUntilAsync(8) { delivered = await Self.delivered(titled: title); return delivered != nil }
    let state = await eval(page.handle, "note('\(title)')") ?? "nil"
    check("notifications-banner-after-un-use",
          shown && delivered.map { NotificationCenterSharing.owner(ofUserInfo: $0.request.content.userInfo) == .sites } == true,
          "delivered=\(shown) page (shown,clicks,closed,error)=\(state)")
    // Chromium's service runs while it has a notification up (it stops when none is left), and shares the center.
    check("notifications-shared-delegate",
          center.delegate === AgentNotifications.shared && AgentNotifications.shared.sharing.chromiumDelegate != nil,
          "center delegate is Dew's=\(center.delegate === AgentNotifications.shared) "
            + "Chromium's registered=\(AgentNotifications.shared.sharing.chromiumDelegate != nil)")
    await holdSiteBannerForCapture()

    // A click, as macOS reports it to the center's delegate (Dew's): it goes on to Chromium, and the page's tab comes
    // forward.
    if let delivered, let response = Self.clickResponse(for: delivered) {
      let ownBefore = AgentNotifications.shared.lastOwnResponseForTesting
      let activationsBefore = harness.activationRequests.count
      await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        AgentNotifications.shared.userNotificationCenter(center, didReceive: response) { done.resume() }
      }
      let focused = await waitUntil(6) { [self] in
        harness.activationRequests.dropFirst(activationsBefore).contains { $0.0 == page.handle.id && $0.1 == .pageFocus }
      }
      let after = await eval(page.handle, "note('\(title)')") ?? "nil"
      check("notifications-site-click-goes-to-chromium",
            focused && after.split(separator: ",").dropFirst().first == "1"
              && AgentNotifications.shared.lastOwnResponseForTesting == ownBefore,
            "its tab asked to come forward=\(focused) page (shown,clicks,closed,error)=\(after) "
              + "handled by Dew=\(AgentNotifications.shared.lastOwnResponseForTesting != ownBefore)")
    } else {
      check("notifications-site-click-goes-to-chromium", false, "no banner, or no click response could be made")
    }

    // Dew's own notification (a Dew Agent question's, by its `dew.` id) stays with Dew's delegate.
    let own = "dew.selftest.\(UUID().uuidString)"
    let content = UNMutableNotificationContent()
    content.title = "Dew self-test question"
    try? await center.add(UNNotificationRequest(identifier: own, content: content, trigger: nil))
    var ownDelivered: UNNotification?
    _ = await waitUntilAsync(6) {
      ownDelivered = await center.deliveredNotifications().first { $0.request.identifier == own }
      return ownDelivered != nil
    }
    if let ownDelivered, let response = Self.clickResponse(for: ownDelivered) {
      let clicksBefore = await eval(page.handle, "note('\(title)')") ?? "nil"
      await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        AgentNotifications.shared.userNotificationCenter(center, didReceive: response) { done.resume() }
      }
      let handled = await waitUntil(3) { AgentNotifications.shared.lastOwnResponseForTesting == own }
      let clicksAfter = await eval(page.handle, "note('\(title)')") ?? "nil"
      check("notifications-dew-click-stays-dew",
            handled && clicksAfter == clicksBefore,
            "handled by Dew=\(AgentNotifications.shared.lastOwnResponseForTesting == own) page before=\(clicksBefore) after=\(clicksAfter)")
    } else {
      check("notifications-dew-click-stays-dew", false, "Dew's own notification wasn't delivered")
    }
    center.removeDeliveredNotifications(withIdentifiers: [own])

    // `SELFTEST_NOTIFICATION_REAL_CLICK=1` (a foreground run, Notification Center running): a real click on a site's
    // banner reaches the page and leaves Dew where it is, as in Chrome: macOS doesn't bring Dew forward for it
    // (`shouldBackgroundDefaultAction`), and Dew doesn't either. A click handler that calls window.focus() asks for its
    // tab; what the app then does with its window (forward, to its desktop) is the desktop E2E's. Finder comes forward
    // first and Dew must be in the background before the banner is posted; the run then clicks the banner itself
    // (`clickNotificationBanner`: found in Notification Center's accessibility tree, then a mouse click posted at its
    // center, AXPress if that can't be posted; needs Accessibility and PostEvent for this Dew, which the test Macs grant
    // the dev id), and macOS hands the click to Dew. No banner found is ENV; a click that brings Dew forward by itself,
    // doesn't reach the page, or whose page's focus doesn't ask for its tab fails.
    if ProcessInfo.processInfo.environment["SELFTEST_NOTIFICATION_REAL_CLICK"] == "1" {
      for focus in [false, true] {
        let checkName = "notifications-real-click-reaches-page-\(focus ? "with" : "without")-focus"
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
        let inBackground = await waitUntil(5) { !NSApp.isActive }
        guard inBackground else {
          envBlocked(checkName, "Dew stayed in front after Finder was brought forward: nothing to show")
          continue
        }
        guard AXIsProcessTrusted() else {
          envBlocked(checkName, "this Dew has no Accessibility permission: it can't click the banner")
          continue
        }
        let name = "Dew self-test click \(focus ? "focus" : "nofocus") \(UUID().uuidString.prefix(4))"
        let activationsBefore = harness.activationRequests.count
        _ = await eval(page.handle, "notify('\(name)', false, \(focus))")
        var how: String?, activeBefore = true
        for _ in 0..<40 where how == nil {
          try? await Task.sleep(nanoseconds: 250_000_000)
          activeBefore = NSApp.isActive
          how = Self.clickNotificationBanner(containing: name)
        }
        guard let how else {
          envBlocked(checkName, "no banner with its title in Notification Center's accessibility tree (searched "
                     + "\(Self.bannerSearchDepth) levels deep for 10 s): nothing to click")
          _ = await eval(page.handle, "closeNote('\(name)')")
          continue
        }
        let clicked = await waitUntilAsync(8) {
          (await self.eval(page.handle, "note('\(name)')") ?? "").split(separator: ",").dropFirst().first == "1"
        }
        let asked = await waitUntil(focus ? 3 : 1) { [self] in
          harness.activationRequests.dropFirst(activationsBefore).contains { $0.0 == page.handle.id && $0.1 == .pageFocus }
        }
        let active = NSApp.isActive
        let stays = await Self.delivered(titled: name) != nil
        check(checkName, !activeBefore && clicked && !active && asked == focus,
              "banner clicked by=\(how) Dew active before=\(activeBefore) page clicked=\(clicked) Dew active after=\(active) "
                + "its tab asked to come forward=\(asked) banner still in Notification Center=\(stays)")
        _ = await eval(page.handle, "closeNote('\(name)')")
      }
    }

    // The page closes its banner: it leaves the center.
    _ = await eval(page.handle, "closeNote('\(title)')")
    let gone = await waitUntilAsync(6) { await Self.delivered(titled: title) == nil }
    check("notifications-site-close-removes-it", gone, "still delivered=\(!gone)")
    harness.closeTab(page)
    harness.selectTab(t)
  }

  static func delivered(titled title: String) async -> UNNotification? {
    await UNUserNotificationCenter.current().deliveredNotifications().first { $0.request.content.title == title }
  }

  /// The response macOS makes for a click on the notification's body (`+[UNNotificationResponse
  /// responseWithNotification:actionIdentifier:]`, not public: test only).
  static func clickResponse(for notification: UNNotification,
                            action: String = UNNotificationDefaultActionIdentifier) -> UNNotificationResponse? {
    let make = NSSelectorFromString("responseWithNotification:actionIdentifier:")
    guard (UNNotificationResponse.self as AnyObject).responds(to: make) else { return nil }
    return (UNNotificationResponse.self as AnyObject)
      .perform(make, with: notification, with: action)?
      .takeUnretainedValue() as? UNNotificationResponse
  }

  /// How deep `clickNotificationBanner` looks in Notification Center's accessibility tree.
  static let bannerSearchDepth = 14

  /// Clicks the banner or Notification Center entry whose accessibility label contains `text`, found in Notification
  /// Center's own accessibility tree: a mouse click posted at the center of its frame, as a person's (needs PostEvent),
  /// else AXPress on it. Says which ("mouse" / "AXPress"); nil when there's no such banner yet or neither worked.
  static func clickNotificationBanner(containing text: String) -> String? {
    guard let center = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first
    else { return nil }
    func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
      var value: AnyObject?
      AXUIElementCopyAttributeValue(element, name as CFString, &value)
      return value
    }
    func find(_ element: AXUIElement, depth: Int) -> AXUIElement? {
      let label = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap { attribute(element, $0) as? String }.joined(separator: " ")
      if (attribute(element, kAXRoleAttribute) as? String) == kAXGroupRole, label.contains(text) { return element }
      guard depth < bannerSearchDepth else { return nil }
      for child in (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
        if let found = find(child, depth: depth + 1) { return found }
      }
      return nil
    }
    guard let banner = find(AXUIElementCreateApplication(center.processIdentifier), depth: 0) else { return nil }
    var origin = CGPoint.zero, size = CGSize.zero
    if let position = attribute(banner, kAXPositionAttribute), let extent = attribute(banner, kAXSizeAttribute),
       AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(extent as! AXValue, .cgSize, &size),
       size.width > 0, size.height > 0 {
      // Global coordinates, top-left origin: what CGEvent takes.
      let point = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
      let source = CGEventSource(stateID: .hidSystemState)
      if let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
         let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left),
         CGPreflightPostEventAccess(), E2ERealInput.canPost {   // background mode: the accessibility press below
        E2ERealInput.post(down)
        E2ERealInput.post(up)
        return "mouse"
      }
    }
    return AXUIElementPerformAction(banner, kAXPressAction as CFString) == .success ? "AXPress" : nil
  }

  /// Polls an async condition every 50 ms until it holds or `timeout` passes.
  func waitUntilAsync(_ timeout: TimeInterval, _ condition: () async -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
      if await condition() { return true }
      try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return await condition()
  }

  /// `SELFTEST_NOTIFICATION_HOLD=SECONDS` (screen captures of a run): keeps the banner up that long before going on.
  func holdSiteBannerForCapture() async {
    guard let text = ProcessInfo.processInfo.environment["SELFTEST_NOTIFICATION_HOLD"], let s = Double(text), s > 0 else { return }
    try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
  }
}
