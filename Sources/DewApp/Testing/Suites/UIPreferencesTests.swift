import AppKit
import DewCore

/// Preferences: the Preferences modal's rows change what they say. Clicks
/// the real switches, then checks the effect in the app and in a Chromium page. Every preference is restored.
///
/// Controls are found through `E2EViewFrames` (`.e2eFrame`, set by the Preferences views). Advanced opens at the top of
/// its lazy list, with "Preview URL" and "Third-party cookies" below the fold (no views yet): the list is scrolled with
/// the wheel until they exist and are in sight.
extension UISuites {
  func addPreferencesTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .foreground, .fixtures]

    s.test("preferences: Advanced switches take effect (Preview URL shows the link pill, Always show top bar, notifications Never / Current workspace)",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = (links: app.preferences.showLinksOnHover, autoHide: app.preferences.enableAutoHideTopBar,
                   notifications: app.preferences.notificationSetting)
      defer {
        env.modals.dismiss()
        app.setBoolPreference(.showLinksOnHover, saved.links)
        app.setBoolPreference(.enableAutoHideTopbar, saved.autoHide)
        app.notificationSetting = saved.notifications
      }
      app.setBoolPreference(.showLinksOnHover, false)
      app.setBoolPreference(.enableAutoHideTopbar, false)

      let page = try await ctx.workspace(d, "Prefs", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let tabID = try ctx.unwrap(UUID(uuidString: page["a"]), "tab id")
      let tab = try ctx.unwrap(app.library.tab(withID: tabID), "tab")
      try await ctx.clickRow(d, w, page["a"])
      try await ctx.waitUntil("the fixture page loaded", timeout: 10) { tab.liveState.loadState == .loaded(nil) }
      let browser = try ctx.unwrap(app.runtime.browser(for: tab), "page browser")

      // Open Preferences › Advanced and click the "Preview URL" switch.
      env.modals.present(.accountPreferences(.advanced))
      @MainActor func clickToggle(_ title: String) async throws {
        let f = try await ctx.visibleControl("preferences.toggle.\(title)", in: w, "\(title) switch", scrollingIn: "preferences.advanced.list")
        await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
      }
      try await clickToggle("Preview URL")
      try await ctx.waitUntil("Preview URL on", timeout: 2) { app.preferences.showLinksOnHover }
      ctx.capture(w, "preferences-pages-and-links")

      // "Always show top bar" off: the top bar floats (auto-hides).
      try await clickToggle("Always show top bar")
      try await ctx.waitUntil("top bar auto-hides", timeout: 2) { app.preferences.enableAutoHideTopBar && app.layout.autoHideTopBar }
      try await clickToggle("Always show top bar")
      try await ctx.waitUntil("top bar always shown again", timeout: 2) { !app.layout.autoHideTopBar }

      // Close with the red button, hover a link: the pill names where it goes.
      let close = try await ctx.visibleControl("preferences.close", in: w, "close button")
      await E2EInput.click(at: NSPoint(x: close.midX, y: close.midY), in: w)
      try await ctx.waitUntil("Preferences closed", timeout: 2) { env.modals.modal == nil }
      let center = try await browser.evaluateJavaScript(
        "(() => { const r = document.getElementById('to-b').getBoundingClientRect(); return {x: r.left + r.width / 2, y: r.top + r.height / 2}; })()")
      let json = try ctx.unwrap(center.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Double] }, "link center")
      let zoom = pow(1.2, browser.state.zoomLevel)
      let x = (json["x"] ?? 0) * zoom, y = (json["y"] ?? 0) * zoom
      let view = browser.view
      let point = view.convert(NSPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y), to: nil)
      await E2EInput.hover(to: point, in: w)
      try await ctx.waitUntil("the hovered link reaches the tab", timeout: 3) { tab.liveState.hoveredLinkURL?.path == "/nav/b.html" }
      try await ctx.waitUntil("the link pill shows", timeout: 2) { E2EViewFrames.frame("page.linkPreview", in: w) != nil }
      ctx.capture(w, "preferences-link-preview")

      // Notifications › Never: Chromium denies notifications to every site, and the page drops the ones it creates.
      app.notificationSetting = .none
      try await ctx.waitUntil("Notification.permission is denied", timeout: 3) {
        (try? await browser.evaluateJavaScript("Notification.permission")) == "\"denied\""
      }
      // Current workspace only: a page in another workspace is muted; its notification badges its workspace.
      app.notificationSetting = .currentWorkspace
      let other = try await ctx.workspace(d, "Prefs other", tree: [("o", [])])
      try await ctx.waitUntil("the first workspace's page is muted", timeout: 3) {
        (try? await browser.evaluateJavaScript("window.__dewNotificationsMuted === true")) == "true"
      }
      _ = try? await browser.evaluateJavaScript("new Notification('E2E'); true")
      let firstWorkspace = try ctx.unwrap(tab.workspace, "page workspace")
      try await ctx.waitUntil("the dropped notification badges its workspace", timeout: 3) { firstWorkspace.showBadge }
      _ = other
      app.notificationSetting = .all
      try await ctx.waitUntil("Show all: permission back to the default", timeout: 3) {
        (try? await browser.evaluateJavaScript("Notification.permission")) == "\"default\""
      }
    }

    s.test("settings: Third-party cookies asks for a restart; Later returns to Websites", requires: shell) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = app.preferences.allowThirdPartyCookies
      defer {
        env.modals.dismiss()
        app.setBoolPreference(.allowThirdPartyCookies, saved)
      }
      env.modals.present(.accountPreferences(.advanced))
      let f = try await ctx.visibleControl("preferences.toggle.Third-party cookies", in: w, "Third-party cookies switch",
                                           scrollingIn: "preferences.advanced.list")
      await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
      try await ctx.waitUntil("the preference flipped", timeout: 2) { app.preferences.allowThirdPartyCookies != saved }
      try await ctx.waitUntil("\"Preferences changed\" shows", timeout: 2) {
        if case .modalAlert(let content, _) = env.modals.modal { return content.title == "Preferences changed" }
        return false
      }
      ctx.capture(w, "preferences-restart-alert")
      if case .modalAlert(let content, _) = env.modals.modal, let later = content.buttons.first(where: { $0.title == "Later" }) { later.action() }
      try await ctx.waitUntil("Later returns to Settings › Websites", timeout: 2) {
        if case .accountPreferences(.websiteSettings(.settings)) = env.modals.modal { return true }
        return false
      }
    }
  }
}
