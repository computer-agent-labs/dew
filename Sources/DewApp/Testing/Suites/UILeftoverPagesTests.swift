import AppKit
import DewCore

/// UI track (leftover pages, as in Arc): a page left behind once it did its job closes by itself and the
/// person is back on the page that opened it (`LeftoverPages`). A subpage that only handed a link to another app
/// (Zoom's join page) closes once the app took it; a sign-in subpage the provider sent back to the site closes, and the
/// page the sign-in started from is shown and reloaded. Both say so in a toast with Undo. No app is really opened: the
/// runtime's `openInOtherApp` records the links. The links are FaceTime's (on every Mac). A page whose "open in the
/// app" the person clicked stays.
extension UISuites {
  func addLeftoverPagesTests(_ s: E2ESuite) {
    s.test("leftover pages: a subpage that opened an app by itself closes, its opener is back; Undo; one clicked stays; in its tab, back",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let link = "facetime:e2e@example.invalid"
      let appID = NSWorkspace.shared.urlForApplication(toOpen: URL(string: link)!).flatMap { Bundle(url: $0)?.bundleIdentifier }
      guard let appID else { try ctx.skip("no facetime: handler on this Mac") }
      var opened: [URL] = []
      let realOpen = app.runtime.openInOtherApp
      let savedApps = app.preferences.appsOpenedWithoutAsking
      app.runtime.openInOtherApp = { opened.append($0); return true }
      app.preferences.appsOpenedWithoutAsking = []
      ctx.onCleanup {
        app.runtime.openInOtherApp = realOpen
        app.preferences.appsOpenedWithoutAsking = savedApps
      }

      let t = try await ctx.workspace(d, "Leftover", tree: [("page", []), ("other", [])])
      let (ws, page) = (t.ws, t["page"])
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.loadFixture(b, "/popup/leftover.html")

      @MainActor func openAppLinkSubpage() async throws -> String {
        _ = try await ctx.js(b, "document.getElementById('open-app-link').click(), true", userGesture: true)
        try await ctx.waitUntil("the subpage opens under the page", timeout: 5) { ctx.children(d, ws, of: page).count == 1 }
        let child = ctx.children(d, ws, of: page)[0]
        try await ctx.waitUntil("switched to the subpage", timeout: 3) { d.e2eActiveTabID() == child }
        return child
      }
      @MainActor func asked() -> Bool { if case .externalProtocol? = app.modals.current { return true } else { return false } }

      try await ctx.step("the subpage asks \"Open FaceTime?\"; Go! opens it, the subpage closes and the page is back") {
        let child = try await openAppLinkSubpage()
        try await ctx.waitUntil("\"Open <app>?\" asked", timeout: 5) { asked() }
        await ctx.sleep(0.3)
        ctx.capture(w, "leftover-open-app-question")
        ctx.expect(opened.isEmpty, "nothing opened before the answer")
        await E2EInput.press(.returnKey, in: w)
        try await ctx.waitUntil("the app link is handed over", timeout: 3) { opened.count == 1 }
        ctx.expectEqual(opened.first?.absoluteString, link, "the page's link")
        try await ctx.waitUntil("the subpage closes", timeout: 3) { ctx.tab(d, child) == nil }
        try await ctx.waitUntil("its opener is shown again", timeout: 3) { ctx.isDisplayed(d, w, page) }
        ctx.expect(app.toasts.visibleToasts.contains { $0.title.hasPrefix("Opened in ") && $0.action?.title == "Undo" },
                   "a toast says it opened in the app, with Undo", app.toasts.visibleToasts.map(\.title).joined(separator: ", "))
        ctx.capture(w, "leftover-closed")

        app.undo()
        try await ctx.waitUntil("Undo brings the subpage back", timeout: 3) { ctx.tab(d, child) != nil }
        ctx.expect(ctx.isDescendant(d, child, of: page), "under its page again")
        await d.e2eCloseTab(id: child)
        try await ctx.clickRow(d, w, page)
      }

      try await ctx.step("\"Always allow\" kept: no question, the subpage still closes") {
        app.preferences.appsOpenedWithoutAsking = [appID]
        opened = []
        let child = try await openAppLinkSubpage()
        try await ctx.waitUntil("the app link is handed over without asking", timeout: 5) { opened.count == 1 }
        ctx.expect(!asked(), "nothing asked")
        try await ctx.waitUntil("the subpage closes", timeout: 3) { ctx.tab(d, child) == nil }
        try await ctx.waitUntil("its opener is shown again", timeout: 3) { ctx.isDisplayed(d, w, page) }
      }

      try await ctx.step("a click on the page's own \"open in the app\" leaves it open: the person is using it") {
        opened = []
        _ = try await ctx.js(b, "location.href = \(ctx.jsString(link)), true", userGesture: true)
        try await ctx.waitUntil("the app link is handed over", timeout: 5) { opened.count == 1 }
        await ctx.sleep(0.5)
        ctx.expect(ctx.tab(d, page) != nil, "the page stays")
        ctx.expect(ctx.isDisplayed(d, w, page), "and is still shown")
        try await ctx.waitForJS(b, "location.pathname === '/popup/leftover.html'", timeout: 3)
      }

      try await ctx.step("a launcher page opened in the page's own tab goes back to the page before it") {
        opened = []
        var parts = try ctx.unwrap(URLComponents(url: try ctx.fixture("/popup/app-link.html", ["to": link]), resolvingAgainstBaseURL: false), "url")
        parts.host = "localhost"   // another site than the page before it (127.0.0.1)
        b.load(try ctx.unwrap(parts.url, "launcher url"))
        try await ctx.waitUntil("the app link is handed over", timeout: 8) { opened.count == 1 }
        try await ctx.waitForJS(b, "location.hostname === '127.0.0.1' && location.pathname === '/popup/leftover.html'", timeout: 5)
        ctx.expect(ctx.tab(d, page) != nil, "the page stays, back on the page before")
        ctx.expect(ctx.isDisplayed(d, w, page), "and is still shown")
      }

      try await ctx.step("Preferences › External links lists the app; Remove asks again next time") {
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        env.modals.present(.accountPreferences(.pagesAndLinks))
        ctx.onCleanup { env.modals.dismiss() }
        let remove = try await ctx.visibleControl("preferences.externalLinks.removeApp.\(appID)", in: w, "the app's Remove")
        ctx.capture(w, "preferences-apps-opened-without-asking")
        await E2EInput.click(at: NSPoint(x: remove.midX, y: remove.midY), in: w)
        try await ctx.waitUntil("Remove takes the app off the list", timeout: 3) {
          !app.preferences.appsOpenedWithoutAsking.contains(appID)
            && E2EViewFrames.frame("preferences.externalLinks.removeApp.\(appID)", in: w) == nil
        }
        env.modals.dismiss()
        opened = []
        _ = try await ctx.js(b, "location.href = \(ctx.jsString(link)), true", userGesture: true)
        try await ctx.waitUntil("\"Open <app>?\" asked again", timeout: 5) { asked() }
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("Esc cancels", timeout: 3) { !asked() }
        ctx.expect(opened.isEmpty, "nothing opened")
      }
    }

    s.test("leftover pages: a sign-in subpage sent back to the site closes; the page it started from is shown, reloaded",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Sign-in leftover", tree: [("page", []), ("other", [])])
      let (ws, page) = (t.ws, t["page"])
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.loadFixture(b, "/popup/leftover.html")
      let loadID = try await ctx.js(b, "window.__loadID").string

      _ = try await ctx.js(b, "document.getElementById('open-sign-in').click(), true", userGesture: true)
      try await ctx.waitUntil("the sign-in subpage opens under the page", timeout: 5) { ctx.children(d, ws, of: page).count == 1 }
      let child = ctx.children(d, ws, of: page)[0]
      try await ctx.waitUntil("switched to the sign-in subpage", timeout: 3) { d.e2eActiveTabID() == child }
      let signIn = try ctx.unwrap(d.e2eBrowser(tabID: child), "sign-in browser")
      try await ctx.waitForJS(signIn, "location.pathname === '/popup/signin/authorize.html' && window.__ready === true", timeout: 10)
      await ctx.sleep(LeftoverPages.signInGrace + 0.5)
      ctx.expect(ctx.tab(d, child) != nil, "the sign-in page stays while the person signs in")

      await E2EInput.click(at: try await ctx.windowPoint(for: "#continue", handle: signIn), in: w)
      try await ctx.waitUntil("the provider sends the subpage back to the site", timeout: 5) {
        signIn.state.url?.query()?.contains("signedin=1") == true
      }
      ctx.expect(ctx.tab(d, child) != nil, "it gets a moment to close itself first")
      try await ctx.waitUntil("the signed-in subpage closes", timeout: LeftoverPages.signInGrace + 4) { ctx.tab(d, child) == nil }
      try await ctx.waitUntil("the page the sign-in started from is shown", timeout: 3) { ctx.isDisplayed(d, w, page) }
      try await ctx.waitForJS(b, "window.__ready === true && window.__loadID !== \(ctx.jsString(loadID ?? ""))", timeout: 10)
      ctx.expect(app.toasts.visibleToasts.contains { $0.title == "Signed in" && $0.action?.title == "Undo" },
                 "a toast says so, with Undo", app.toasts.visibleToasts.map(\.title).joined(separator: ", "))
      ctx.capture(w, "leftover-signed-in")
    }
  }
}
