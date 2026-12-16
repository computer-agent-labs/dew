#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices
import DewCore
import DewEngine
import UserNotifications

/// A click on a site's notification does what the site chooses, as in Chrome (`SiteNotificationClicks`,
/// `BrowserWindows.bringPageForward`): when its click handler focuses a page of the site (`window.focus()`, from the
/// notification's own page or another of the site's), or its service worker does (`client.focus()`, also from an action
/// button), or opens one (`clients.openWindow()`, or Chromium's tab of the site when the notification's page is gone),
/// the person is taken to that page in its main window left on another desktop, Dew in front. When the site focuses
/// nothing, nothing happens: the person stays where they are and Dew isn't brought forward. With the window on the person's desktop the
/// page shows there, no desktop changes. Every case checks that Dew heard the click (`SiteNotificationClicks.counts`)
/// and that the page or worker ran its click handler, and whether a page of the site used the click: a page's own
/// `window.focus()` reaches Dew only while Chromium allows it (the notification's click handler, a worker's
/// `notificationclick`), never from a script run with an injected gesture. The notification is posted by the page or
/// its worker as on any site (macOS must allow this Dew's notifications), and its click is handed to Dew's notification
/// center delegate as macOS hands it over. The person goes to another desktop (⌃→), another app's window in front
/// there. Needs "switch to a Space with open windows for the application", Accessibility and event posting: a test
/// Mac's VM (`--macos 26`), launched with `--system-notifications` (run-e2e.sh adds it to this spec). `--e2e-notification-cases=a,b` runs only those.
/// Each case logs one `NOTIFICATION` line.
extension UISuites {
  func addDesktopNotificationTests(_ s: E2ESuite) {
    s.test("desktop: a click on a site's notification takes the person to its page's window and desktop",
           timeout: 600, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let windows = try ctx.unwrap(app.services.windows, "windows")
      let switches = CFPreferencesCopyAppValue("workspaces-auto-swoosh" as CFString, "com.apple.dock" as CFString) as? Bool != false
      guard switches else { try ctx.envBlocked("\"switch to a Space with open windows for the application\" is off here") }
      guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else { try ctx.envBlocked("no Accessibility or event posting here") }
      guard DewEngineBootstrap.siteNotificationsUseUserNotifications else {
        try ctx.envBlocked("sites' notifications don't go through macOS here: run this spec on its own (run-e2e.sh adds "
                           + "--system-notifications; test launches keep them in Chromium's own pop-ups), on an engine with patch 0038")
      }
      let center = UNUserNotificationCenter.current()
      // macOS's ask (Dew asks once at launch while macOS hasn't decided): answered Allow here, in Notification Center.
      // While it's up unanswered macOS already reads .denied, so it's looked for until the status is .authorized.
      var status = await center.notificationSettings().authorizationStatus
      var answered = "not needed"
      if status != .authorized {
        answered = "no ask showed"
        _ = await ctx.poll(timeout: 15, interval: 0.25) {
          if let how = Self.allowNotificationsAsk() { answered = how }
          status = await center.notificationSettings().authorizationStatus
          return status == .authorized
        }
      }
      // Where macOS stood at Dew's launch, and how it answered Dew's own ask then; and its settings entry for this Dew.
      let atLaunch = DewEngineBootstrap.siteNotificationsLaunchStatus.map { String($0.rawValue) } ?? "unread"
      let launchAsk = DewEngineBootstrap.siteNotificationsAskedAtLaunch ? "asked" : "not asked"
      let entry = (CFPreferencesCopyAppValue("apps" as CFString, "com.apple.ncprefs" as CFString) as? [[String: Any]])?
        .first { ($0["bundle-id"] as? String) == Bundle.main.bundleIdentifier }
        .map { e in e.keys.sorted().filter { $0 != "path" }.map { "\($0)=\(e[$0].map { "\($0)" } ?? "")" }.joined(separator: " ") } ?? "none"
      let banners = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").isEmpty ? "not running" : "running"
      ctx.log("NOTIFICATION setup: macOS allows Dew's notifications \(status == .authorized) (status \(status.rawValue)), "
                + "its ask: \(answered); at launch status \(atLaunch), Dew's ask \(launchAsk); Notification Center \(banners); "
                + "macOS's entry for this Dew: \(entry)")
      guard status == .authorized else {
        try ctx.envBlocked("macOS hasn't allowed this Dew's notifications (status \(status.rawValue), its ask: \(answered), "
                           + "at launch \(atLaunch), Dew's ask \(launchAsk), Notification Center \(banners)); "
                           + "its ask is answered only while Notification Center runs")
      }
      let home = try ctx.unwrap(DesktopSpaces.desktops(of: w).first, "the main window's desktop")
      if DesktopSpaces.other(than: home) == nil { MissionControlDesktops.addDesktop() }
      let away = try ctx.unwrap(DesktopSpaces.other(than: home), "a second desktop (added in Mission Control)")

      let only = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--e2e-notification-cases=") }
        .map { Set($0.dropFirst("--e2e-notification-cases=".count).split(separator: ",").map(String.init)) }
      func runs(_ key: String) -> Bool { only?.contains(key) ?? true }

      // The site's page in the main window, another page of its workspace showing; notifications allowed for the site,
      // its worker registered.
      let t = try await ctx.workspace(d, "Notifies", tree: [("site", []), ("other", []), ("gone", [])],
                                      urls: [try ctx.fixture("/engine/notifications.html"), try ctx.fixture("/tab", ["n": "other"]),
                                             try ctx.fixture("/engine/notifications.html")])
      try await ctx.clickRow(d, w, t["site"])
      let page = try await ctx.readyBrowser(d, w, t["site"], fixtureReady: false)
      let siteID = try ctx.unwrap(UUID(uuidString: t["site"]), "the site's page")
      if (try? await ctx.js(page, "Notification.permission"))?.string != "granted" {
        _ = try await ctx.js(page, "(Notification.requestPermission(), true)", userGesture: true)
        var request: (any PermissionRequest)?
        try await ctx.waitUntil("the site's notification question", timeout: 6) {
          if case .permission(let r, _) = PageCards.existingPresenter(for: siteID)?.current { request = r }
          return request != nil
        }
        request?.respond(.allow, remember: true)
        try await ctx.waitForJS(page, "Notification.permission === 'granted'", timeout: 5)
      }
      _ = try await ctx.js(page, """
        (() => { window.__sw = []; navigator.serviceWorker.onmessage = e => __sw.push(e.data);
        navigator.serviceWorker.register('/engine/notify-focus-sw.js').then(() => navigator.serviceWorker.ready)
          .then(() => __sw.push('ready'), e => __sw.push('error ' + e)); return 1 })()
        """)
      try await ctx.waitForJS(page, "__sw.includes('ready')", timeout: 10)

      var results: [(String, String)] = []

      /// The display home, Dew active, the main window key with the other page showing.
      @MainActor func backHome() async throws {
        if w.isMiniaturized { w.deminiaturize(nil) }
        if DesktopSpaces.desktops(of: w) != [home] { DesktopSpaces.move(w, to: home) }
        if DesktopSpaces.active() != home { await MissionControlDesktops.step(toward: home, from: DesktopSpaces.active(), ctx) }
        windows.activate(app)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        _ = await ctx.poll(timeout: 3) { NSApp.isActive && w.isKeyWindow && w.isOnActiveSpace }
        try await ctx.clickRow(d, w, t["other"])
        try await ctx.waitUntil("the other page shows", timeout: 5) { ctx.isDisplayed(d, w, t["other"]) }
        await ctx.sleep(0.4)
      }
      ctx.onCleanup { try? await backHome() }

      /// Another app's window in front on the desktop showing.
      @MainActor func cover(_ label: String) async throws -> CoverWindow {
        let area = try ctx.unwrap(NSScreen.screens.first, "primary display").visibleFrame
        let window = try await CoverWindow(ctx, NSRect(x: area.minX + 80, y: area.minY + 80, width: 700, height: 500))
        ctx.onCleanup { window.close() }
        try await ctx.waitUntil("\(label): the other app in front", timeout: 8) {
          !NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid
        }
        return window
      }

      /// Clicks and claims before the current case's click (`SiteNotificationClicks.counts`).
      var before = SiteNotificationClicks.shared.counts

      /// The notification posted (`js` from `from`, else the site's page) and delivered.
      @MainActor func post(_ label: String, title: String, posting js: String, from: (any BrowserHandle)? = nil) async throws -> UNNotification {
        _ = try await ctx.js(from ?? page, js)
        var delivered: UNNotification?
        try await ctx.waitUntil("\(label): its notification delivered", timeout: 10, poll: 0.25) {
          delivered = await SelfTestRunner.delivered(titled: title)
          return delivered != nil
        }
        return try ctx.unwrap(delivered, "\(label): its notification")
      }

      /// The notification posted (`js` from the page), then clicked as macOS reports a click on it: Dew records it.
      @MainActor func click(_ label: String, title: String, posting js: String, action: String = UNNotificationDefaultActionIdentifier) async throws {
        try await respond(label, to: try await post(label, title: title, posting: js), action: action)
      }

      /// A click on `note` (its banner, or one of its action buttons) as macOS reports it: Dew records it.
      @MainActor func respond(_ label: String, to note: UNNotification, action: String = UNNotificationDefaultActionIdentifier) async throws {
        let response = try ctx.unwrap(SelfTestRunner.clickResponse(for: note, action: action), "\(label): a click response")
        before = SiteNotificationClicks.shared.counts
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
          AgentNotifications.shared.userNotificationCenter(center, didReceive: response) { done.resume() }
        }
        try ctx.require(SiteNotificationClicks.shared.counts.clicks == before.clicks + 1, "\(label): Dew recorded the site's click")
      }

      /// Whether a page of the site used the current case's click to come forward (reached Dew as `.pageFocus`).
      @MainActor func claimed() -> Bool { SiteNotificationClicks.shared.counts.claims > before.claims }

      /// Where the person is after the click: on the window's desktop with the page showing, or not.
      @MainActor func outcome(_ label: String, wait: TimeInterval = 3) async -> (switched: Bool, showing: Bool) {
        _ = await ctx.poll(timeout: wait, interval: 0.05) { DesktopSpaces.active() == home && w.isOnActiveSpace && w.isKeyWindow }
        await ctx.sleep(0.4)
        let now = DesktopSpaces.active()
        let switched = now == home && w.isOnActiveSpace
        let showing = ctx.isDisplayed(d, w, t["site"])
        if let screen = NSScreen.screens.first { _ = ctx.captureScreen(screen, "notification-\(label)") }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
        ctx.log("NOTIFICATION \(label): \(switched ? "switched" : "didn't switch") | showing \(now == home ? "home" : now == away ? "away" : "\(now)"), "
                  + "page showing \(showing), Dew active \(NSApp.isActive), window key \(w.isKeyWindow), front app \(front)")
        results.append((label, switched ? "switched" : "didn't switch"))
        return (switched, showing)
      }

      @MainActor func goAway(_ label: String) async throws -> CoverWindow {
        try await backHome()
        await MissionControlDesktops.step(toward: away, from: home, ctx)
        try await ctx.waitUntil("\(label): the display on the other desktop", timeout: 5) { DesktopSpaces.active() == away }
        try ctx.require(!w.isOnActiveSpace, "\(label): the main window off the desktop showing")
        return try await cover(label)
      }

      @MainActor func expectTaken(_ label: String, _ o: (switched: Bool, showing: Bool)) {
        ctx.expect(claimed(), "\(label): the site's page asked to come forward and used the click")
        ctx.expect(o.switched && w.isKeyWindow && NSApp.isActive, "\(label): the person is taken to the main window's desktop, Dew in front")
        ctx.expect(o.showing, "\(label): the site's page shows there")
      }

      /// Nothing happened: the person on the other desktop, the other app in front, the main window's page unchanged.
      @MainActor func expectNothing(_ label: String, _ o: (switched: Bool, showing: Bool)) {
        ctx.expect(!claimed(), "\(label): no page of the site asked to come forward")
        ctx.expect(!o.switched && DesktopSpaces.active() == away, "\(label): the person stays on their desktop", "\(o)")
        ctx.expect(!NSApp.isActive, "\(label): Dew isn't brought forward")
        ctx.expect(!o.showing, "\(label): the main window's page doesn't change")
      }

      // A page's own notification, its click handler not focusing the page: the click reaches the page, nothing else.
      if runs("page") {
        let c = try await goAway("page")
        defer { c.close() }
        let title = "Dew desktop page \(UUID().uuidString.prefix(6))"
        try await click("page", title: title, posting: "notify('\(title)', false, false)")
        try await ctx.waitForJS(page, "note('\(title)').split(',')[1] === '1'", timeout: 3)
        expectNothing("page", await outcome("page", wait: 2))
      }

      // A page's own notification whose click handler focuses the page (`window.focus()`).
      if runs("page-focus") {
        let c = try await goAway("page-focus")
        defer { c.close() }
        let title = "Dew desktop focus \(UUID().uuidString.prefix(6))"
        try await click("page-focus", title: title, posting: "notify('\(title)', false, true)")
        expectTaken("page-focus", await outcome("page-focus"))
        try await ctx.waitForJS(page, "note('\(title)').split(',')[1] === '1'", timeout: 3)
      }

      // A service worker's notification whose click focuses the page (`client.focus()`).
      if runs("worker-focus") {
        let c = try await goAway("worker-focus")
        defer { c.close() }
        let title = "Dew desktop worker \(UUID().uuidString.prefix(6))"
        try await click("worker-focus", title: title, posting: """
          (navigator.serviceWorker.ready.then(r => r.showNotification('\(title)', { data: { mode: 'focus', page: 'notifications.html' } })), 1)
          """)
        expectTaken("worker-focus", await outcome("worker-focus", wait: 5))
        try await ctx.waitForJS(page, "__sw.includes('swclick focus')", timeout: 3)
      }

      // A service worker's notification whose click focuses nothing: no page to go to, so the person stays (as before).
      if runs("worker-none") {
        let c = try await goAway("worker-none")
        defer { c.close() }
        let title = "Dew desktop worker none \(UUID().uuidString.prefix(6))"
        try await click("worker-none", title: title, posting: """
          (navigator.serviceWorker.ready.then(r => r.showNotification('\(title)', { data: { mode: 'none' } })), 1)
          """)
        try await ctx.waitForJS(page, "__sw.includes('swclick none')", timeout: 5)
        expectNothing("worker-none", await outcome("worker-none", wait: 2))
      }

      // A service worker's notification's action button (Chromium's first, `buttonOne`) whose click focuses the page.
      if runs("button") {
        let c = try await goAway("button")
        defer { c.close() }
        let title = "Dew desktop button \(UUID().uuidString.prefix(6))"
        try await click("button", title: title, posting: """
          (navigator.serviceWorker.ready.then(r => r.showNotification('\(title)', { data: { mode: 'focus', page: 'notifications.html' },
            actions: [{ action: 'reply', title: 'Reply' }] })), 1)
          """, action: "buttonOne")
        expectTaken("button", await outcome("button", wait: 5))
        try await ctx.waitForJS(page, "__sw.includes('swclick focus reply')", timeout: 3)
      }

      /// A page the site opened for the click (`marker` in its address) shows in the main window, the person taken there.
      @MainActor func expectOpened(_ label: String, _ o: (switched: Bool, showing: Bool), _ opened: (URL) -> Bool) async {
        ctx.expect(claimed(), "\(label): the page opened for the click used it")
        ctx.expect(o.switched && w.isKeyWindow && NSApp.isActive, "\(label): the person is taken to the main window's desktop, Dew in front")
        let shown = app.displayedPrimaryTab
        ctx.expect(shown.flatMap(\.url).map(opened) == true, "\(label): the page opened for the click shows there",
                   shown?.url?.path ?? "none")
        if let shown, shown.id.uuidString != t["site"], shown.id.uuidString != t["other"] { await d.e2eCloseTab(id: shown.id.uuidString) }
      }

      // A service worker's notification whose click opens a page (`clients.openWindow()`): Chrome makes it, nothing in
      // Dew asking.
      if runs("worker-open") {
        let c = try await goAway("worker-open")
        defer { c.close() }
        let mark = "opened-\(UUID().uuidString.prefix(6))"
        let title = "Dew desktop worker open \(mark)"
        try await click("worker-open", title: title, posting: """
          (navigator.serviceWorker.ready.then(r => r.showNotification('\(title)', { data: { mode: 'open', url: '/tab?n=\(mark)' } })), 1)
          """)
        try await ctx.waitForJS(page, "__sw.includes('swclick open')", timeout: 5)
        await expectOpened("worker-open", await outcome("worker-open", wait: 5)) { $0.query?.contains(mark) == true }
      }

      // A service worker's notification whose click focuses another page of the site than the one that posted it
      // (`client.focus()` on the other page): that page is shown, on its window's desktop.
      if runs("sibling") {
        // The posting page showing this time, so the other page showing after proves the switch to it.
        try await backHome()
        try await ctx.clickRow(d, w, t["site"])
        try await ctx.waitUntil("sibling: the site's page shows", timeout: 5) { ctx.isDisplayed(d, w, t["site"]) }
        await MissionControlDesktops.step(toward: away, from: home, ctx)
        try await ctx.waitUntil("sibling: the display on the other desktop", timeout: 5) { DesktopSpaces.active() == away }
        let c = try await cover("sibling")
        defer { c.close() }
        let title = "Dew desktop sibling \(UUID().uuidString.prefix(6))"
        try await click("sibling", title: title, posting: """
          (navigator.serviceWorker.ready.then(r => r.showNotification('\(title)', { data: { mode: 'focus', page: 'n=other' } })), 1)
          """)
        let o = await outcome("sibling", wait: 5)
        ctx.expect(claimed(), "sibling: the other page asked to come forward and used the click")
        ctx.expect(o.switched && w.isKeyWindow && NSApp.isActive, "sibling: the person is taken to the main window's desktop, Dew in front")
        ctx.expect(ctx.isDisplayed(d, w, t["other"]), "sibling: the page the worker focused shows there")
        try await ctx.waitForJS(page, "__sw.includes('swclick focus')", timeout: 3)
      }

      // The main window on the person's desktop, behind another app: the page shows there, no desktop changes.
      if runs("here") {
        try await backHome()
        let c = try await cover("here")
        defer { c.close() }
        let title = "Dew desktop here \(UUID().uuidString.prefix(6))"
        try await click("here", title: title, posting: "notify('\(title)', false, true)")
        let o = await outcome("here")
        ctx.expect(DesktopSpaces.active() == home && w.isOnActiveSpace && DesktopSpaces.desktops(of: w) == [home],
                   "here: the window stays on the person's desktop, as does the person")
        ctx.expect(claimed(), "here: the site's page asked to come forward and used the click")
        ctx.expect(o.showing && NSApp.isActive, "here: the page shows, Dew in front")
      }

      // A page's own notification clicked after the page closed: Chromium opens the site in a new tab in front.
      if runs("page-gone") {
        try await backHome()
        try await ctx.clickRow(d, w, t["gone"])
        let gone = try await ctx.readyBrowser(d, w, t["gone"], fixtureReady: false)
        let site = gone.state.url
        let title = "Dew desktop gone \(UUID().uuidString.prefix(6))"
        let note = try await post("page-gone", title: title, posting: "notify('\(title)', false, true)", from: gone)
        await d.e2eCloseTab(id: t["gone"])
        try await ctx.waitUntil("page-gone: the page closed", timeout: 5) { d.e2eBrowser(tabID: t["gone"]) == nil }
        let c = try await goAway("page-gone")
        defer { c.close() }
        try await respond("page-gone", to: note)
        await expectOpened("page-gone", await outcome("page-gone", wait: 5)) {
          $0.host() == site?.host() && $0.port == site?.port && ["", "/"].contains($0.path())
        }
      }

      ctx.log("NOTIFICATION summary: " + results.map { "\($0.0)=\($0.1)" }.joined(separator: "; "))
    }
  }

  /// Answers Allow on macOS's ask about this Dew's notifications, found in Notification Center's accessibility tree: an
  /// Allow button, an Allow action on the ask, or Allow in its Options menu. Says which; nil while there's none.
  @MainActor static func allowNotificationsAsk() -> String? {
    guard let center = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first
    else { return nil }
    func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
      var value: AnyObject?
      AXUIElementCopyAttributeValue(element, name as CFString, &value)
      return value
    }
    func label(_ element: AXUIElement) -> String {
      [kAXTitleAttribute, kAXDescriptionAttribute].compactMap { attribute(element, $0) as? String }.joined(separator: " ")
    }
    func isAllow(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("Allow") == .orderedSame }
    func walk(_ element: AXUIElement, depth: Int = 0, _ visit: (AXUIElement) -> Bool) -> AXUIElement? {
      if visit(element) { return element }
      guard depth < 16 else { return nil }
      for child in (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
        if let found = walk(child, depth: depth + 1, visit) { return found }
      }
      return nil
    }
    let root = AXUIElementCreateApplication(center.processIdentifier)
    func role(_ element: AXUIElement) -> String? { attribute(element, kAXRoleAttribute) as? String }
    if let button = walk(root, { [kAXButtonRole, kAXMenuItemRole].contains(role($0) ?? "") && isAllow(label($0)) }),
       AXUIElementPerformAction(button, kAXPressAction as CFString) == .success {
      return "\(role(button) ?? "button") Allow"
    }
    // The ask's own actions (a banner's buttons can show only as actions on it).
    var match: (AXUIElement, String)?
    _ = walk(root) { element in
      var names: CFArray?
      guard AXUIElementCopyActionNames(element, &names) == .success, let list = names as? [String] else { return false }
      for name in list {
        var description: CFString?
        AXUIElementCopyActionDescription(element, name as CFString, &description)
        if isAllow(description as String? ?? "") || (name.hasSuffix("Allow") && !name.contains("Don")) {
          match = (element, name)
          return true
        }
      }
      return false
    }
    if let match, AXUIElementPerformAction(match.0, match.1 as CFString) == .success { return "action \(match.1)" }
    // An Options menu with Allow in it: opened here, answered on a later poll.
    if let options = walk(root, { role($0) == kAXButtonRole && label($0).caseInsensitiveCompare("Options") == .orderedSame }) {
      _ = AXUIElementPerformAction(options, kAXPressAction as CFString)
    }
    return nil
  }
}
