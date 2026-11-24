import AppKit
import DewCore
import DewEngine
import UserNotifications

// `prompts` with `--system-notifications` on an engine with patch 0038: sites' banners go through
// UNUserNotificationCenter, the centre Dew's own notifications use, so usernoted doesn't refuse them once Dew has used
// it ("You can't mix modern clients with legacy clients"). Dew's delegate (`AgentNotifications`) is the centre's and
// shares it with Chromium's. Needs this Dew allowed by macOS for the delivery checks.
extension SelfTestRunner {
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
    // Chromium's service runs while it has a notification up (it stops when none is left), and shares the centre.
    check("notifications-shared-delegate",
          center.delegate === AgentNotifications.shared && AgentNotifications.shared.sharing.chromiumDelegate != nil,
          "centre delegate is Dew's=\(center.delegate === AgentNotifications.shared) "
            + "Chromium's registered=\(AgentNotifications.shared.sharing.chromiumDelegate != nil)")
    await holdSiteBannerForCapture()

    // A click, as macOS reports it to the centre's delegate (Dew's): it goes on to Chromium, and the page's tab comes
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

    // `SELFTEST_NOTIFICATION_REAL_CLICK=1` (a foreground run with something clicking Notification Center's banner while
    // another app is in front): a real click on a site's banner brings Dew forward, whether or not the page's click
    // handler calls window.focus().
    if ProcessInfo.processInfo.environment["SELFTEST_NOTIFICATION_REAL_CLICK"] == "1" {
      for focus in [false, true] {
        let name = "Dew self-test click \(focus ? "focus" : "nofocus") \(UUID().uuidString.prefix(4))"
        _ = await eval(page.handle, "notify('\(name)', false, \(focus))")
        var clicked = false
        for _ in 0..<120 where !clicked {
          try? await Task.sleep(nanoseconds: 250_000_000)
          clicked = (await eval(page.handle, "note('\(name)')") ?? "").split(separator: ",").dropFirst().first == "1"
        }
        let active = await waitUntil(3) { NSApp.isActive }
        let stays = await Self.delivered(titled: name) != nil
        check("notifications-real-click-activates-dew-\(focus ? "with" : "without")-focus", clicked && active,
              "clicked=\(clicked) Dew active after=\(active) banner still in Notification Center=\(stays)")
        _ = await eval(page.handle, "closeNote('\(name)')")
      }
    }

    // The page closes its banner: it leaves the centre.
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
  static func clickResponse(for notification: UNNotification) -> UNNotificationResponse? {
    let make = NSSelectorFromString("responseWithNotification:actionIdentifier:")
    guard (UNNotificationResponse.self as AnyObject).responds(to: make) else { return nil }
    return (UNNotificationResponse.self as AnyObject)
      .perform(make, with: notification, with: UNNotificationDefaultActionIdentifier)?
      .takeUnretainedValue() as? UNNotificationResponse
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
