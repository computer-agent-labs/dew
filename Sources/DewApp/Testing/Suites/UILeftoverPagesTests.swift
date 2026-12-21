#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Leftover pages: a page left behind once it did its job
/// closes by itself and the person is back on the page that opened it (`LeftoverPages`). A subpage that only handed a
/// link to another app (Zoom's join page) closes once the app took it; a sign-in subpage the provider sent back to the
/// site closes, and the page the sign-in started from is shown and reloaded. Both say so in a toast with Undo. No app
/// is really opened: the runtime's `openInOtherApp` records the links. The links are FaceTime's (on every Mac). A page
/// whose "open in the app" the person clicked stays.
extension UISuites {
  func addLeftoverPagesTests(_ s: E2ESuite) {
    s.test("leftover pages: a subpage that opened an app by itself closes, its opener is back; Undo; one clicked stays; in its tab, back",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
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
      @MainActor func asked() -> Bool { if case .externalProtocol? = app.cards.top { return true } else { return false } }

      try await ctx.step("the subpage asks \"Open FaceTime?\"; Go! opens it, the subpage closes and the page is back") {
        let child = try await openAppLinkSubpage()
        try await ctx.waitUntil("\"Open <app>?\" asked", timeout: 5) { asked() }
        await ctx.sleep(0.3)
        ctx.capture(w, "leftover-open-app-question")
        ctx.expect(opened.isEmpty, "nothing opened before the answer")
        // A card at the top right: no key answers it, its Open <App> does, past its double-click guard.
        guard case .externalProtocol(let request)? = app.cards.shownInWindow.last(where: { if case .externalProtocol = $0 { true } else { false } }) else {
          try ctx.fail("no open-app question")
        }
        let name = PromptCopy.appName(at: NSWorkspace.shared.urlForApplication(toOpen: request.url)) ?? "another app"
        await ctx.sleep(NSEvent.doubleClickInterval + 0.4)
        let open = try ctx.unwrap(E2EViewFrames.frame("promptModal.button.Open \(name)", in: w), "its Open \(name)")
        await E2EInput.click(at: NSPoint(x: open.midX, y: open.midY), in: w)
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

      try await ctx.step("\"Always open <App>\" in the card's ⌄ is kept: saved, the next link opens with no question, the subpage still closes") {
        // The card's own Always open row, read back from the preference it saves.
        opened = []
        let first = try await openAppLinkSubpage()
        try await ctx.waitUntil("\"Open <app>?\" asked", timeout: 5) { asked() }
        guard case .externalProtocol(let request)? = app.cards.shownInWindow.last(where: { if case .externalProtocol = $0 { true } else { false } }) else {
          try ctx.fail("no open-app question")
        }
        let name = PromptCopy.appName(at: NSWorkspace.shared.urlForApplication(toOpen: request.url)) ?? "another app"
        await ctx.sleep(NSEvent.doubleClickInterval + 0.4)
        try await AgentDialogE2E.pick(ctx, w, control: "promptModal.button.Open \(name).more", row: "promptModal.button.Open \(name).list.2")
        try await ctx.waitUntil("the app link is handed over", timeout: 3) { opened.count == 1 }
        ctx.expectEqual(app.preferences.appsOpenedWithoutAsking, [appID], "Always open is saved for that app")
        try await ctx.waitUntil("the subpage closes", timeout: 3) { ctx.tab(d, first) == nil }
        try await ctx.waitUntil("its opener is shown again", timeout: 3) { ctx.isDisplayed(d, w, page) }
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

      try await ctx.step("Settings › Pages & Links lists the app; Remove asks again next time") {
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
        // A card at the top right: Esc answers nothing; its Cancel does, past its double-click guard.
        try await ctx.waitUntil("its Cancel on screen", timeout: 3) { E2EViewFrames.frame("promptModal.button.Cancel", in: w) != nil }
        await E2EInput.press(.escape, in: w)
        await ctx.sleep(NSEvent.doubleClickInterval + 0.4)
        ctx.expect(asked(), "Esc answers nothing")
        let cancel = try ctx.unwrap(E2EViewFrames.frame("promptModal.button.Cancel", in: w), "its Cancel")
        await E2EInput.click(at: NSPoint(x: cancel.midX, y: cancel.midY), in: w)
        try await ctx.waitUntil("its Cancel cancels", timeout: 3) { !asked() }
        ctx.expect(opened.isEmpty, "nothing opened")
      }

      // An open-app card goes with the page that asked, so a card left up can't open the old page's app.
      try await ctx.step("an open-app card goes when its page loads again or leaves the screen, answered Cancel") {
        opened = []
        @MainActor func ask() async throws {
          _ = try await ctx.js(b, "location.href = \(ctx.jsString(link)), true", userGesture: true)
          try await ctx.waitUntil("\"Open <app>?\" asked", timeout: 5) { asked() }
        }
        try await ask()
        b.reload(ignoringCache: false)
        try await ctx.waitUntil("the reload takes its card down", timeout: 8) { !asked() }
        try await ctx.waitForJS(b, "document.readyState === 'complete'", timeout: 8)
        try await ask()
        try await ctx.clickRow(d, w, t["other"])
        try await ctx.waitUntil("leaving the page takes its card down", timeout: 5) { !asked() }
        ctx.expect(opened.isEmpty, "nothing opened: Cancel was its answer", "\(opened)")
        try await ctx.clickRow(d, w, page)
      }
    }

    s.test("leftover pages: a sign-in subpage sent back to the site closes; the page it started from is shown, reloaded",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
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

    s.test("leftover pages: a locked page's sign-in: Google-style in the sign-in pop-up, another site's in Peek (gone once signed in, the page goes there), its own site's in the page; an applet's stays put, the signed-in app a page of its own",
           // In front: its clicks go into pop-ups and Peeks, which don't take them reliably while the app is inactive on
           // another desktop (background mode failed at a pop-up click, at a different step from run to run, 2026-11-09).
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Sign-in Peek", tree: [("page", [])])
      let (ws, page) = (t.ws, t["page"])
      let tab = try ctx.unwrap(UUID(uuidString: page).flatMap { app.library.tab(withID: $0) }, "page")
      try await ctx.clickRow(d, w, page)
      var b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.loadFixture(b, "/popup/leftover.html")
      tab.pinned = true
      tab.pinnedURL = tab.url
      let pinnedOn = app.preferences.peekPinnedPageLinks
      app.preferences.peekPinnedPageLinks = true
      ctx.onCleanup {
        app.preferences.peekPinnedPageLinks = pinnedOn
        tab.pinned = false
        if case .popup(let handle, _)? = app.cards.top { app.runtime.closePopup(handle); app.cards.topList.dismissPopup(browserID: handle.id) }
      }
      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.cards.top else { return nil }
        return handle
      }

      // 1. A sign-in on another site that sends it back to the pinned page's site.
      _ = try await ctx.js(b, "document.getElementById('open-sign-in').click(), true", userGesture: true)
      try await ctx.waitUntil("a pop-up shows over the locked page", timeout: 5) { peek() != nil }
      let signIn = try ctx.unwrap(peek(), "sign-in pop-up")
      ctx.expect(!app.runtime.isPeek(signIn), "an identity provider's sign-in: the pop-up, not Peek")
      ctx.expect(ctx.children(d, ws, of: page).isEmpty, "no page added")
      try await ctx.waitForJS(signIn, "location.pathname === '/popup/signin/authorize.html' && window.__ready === true", timeout: 10)
      try await Task.sleep(for: .milliseconds(400))
      await E2EInput.click(at: try await ctx.windowPoint(for: "#continue", handle: signIn), in: w)
      try await ctx.waitUntil("signed in, the pop-up closes", timeout: LeftoverPages.signInGrace + 6) { peek() == nil }
      // Sent back to the pinned page's site, signed in: the pop-up's page is the pinned page's now.
      ctx.expect(app.runtime.browser(for: tab) === signIn, "the locked page is the sign-in's page")
      b = try ctx.unwrap(app.runtime.browser(for: tab), "the locked page's browser")
      try await ctx.waitForJS(b, "location.pathname === '/popup/leftover.html' && window.__signedIn === true", timeout: 10)
      ctx.expect(ctx.isDisplayed(d, w, page), "the locked page it started from is shown, signed in")
      ctx.expect(app.toasts.visibleToasts.contains { $0.title == "Signed in" }, "a toast says so",
                 app.toasts.visibleToasts.map(\.title).joined(separator: ", "))
      ctx.capture(w, "sign-in-popup-back")

      // 1b. The site's own address that sends the page on to its provider (WorkOS's and Auth0's "initiate login"): the
      // sign-in pop-up too, once it's sent there.
      try await ctx.loadFixture(b, "/popup/leftover.html")
      _ = try await ctx.js(b, "document.getElementById('open-login-redirect').click(), true", userGesture: true)
      try await ctx.waitUntil("a pop-up shows over the locked page", timeout: 5) { peek() != nil }
      let redirected = try ctx.unwrap(peek(), "sign-in pop-up")
      try await ctx.waitForJS(redirected, "location.pathname === '/popup/signin/authorize.html' && window.__ready === true", timeout: 10)
      ctx.expect(!app.runtime.isPeek(redirected), "sent on to the provider: the sign-in pop-up, not Peek")
      ctx.expect(peek() === redirected, "shown")
      ctx.expect(ctx.children(d, ws, of: page).isEmpty, "no page added")
      // Drawn as the pop-up's card, with its page in it: no Peek buttons, and no wider than a pop-up.
      try await ctx.waitUntil("its page is in the pop-up's card", timeout: 4) {
        redirected.view.window === w && !redirected.view.isHiddenOrHasHiddenAncestor
          && redirected.view.bounds.width > 100 && redirected.view.bounds.width <= Metrics.popupModalSize.width + 1
      }
      ctx.expect(E2EViewFrames.frame("peek.close", in: w) == nil, "no Peek buttons",
                 "page \(redirected.view.bounds.size) in window: \(redirected.view.window === w)")
      try await Task.sleep(for: .milliseconds(400))
      ctx.capture(w, "sign-in-redirect-as-popup")
      await E2EInput.click(at: try await ctx.windowPoint(for: "#continue", handle: redirected), in: w)
      try await ctx.waitUntil("signed in, the pop-up closes", timeout: LeftoverPages.signInGrace + 6) { peek() == nil }
      ctx.expect(app.runtime.browser(for: tab) === redirected, "the locked page is the sign-in's page")
      b = try ctx.unwrap(app.runtime.browser(for: tab), "the locked page's browser")
      try await ctx.waitForJS(b, "location.pathname === '/popup/leftover.html' && window.__signedIn === true", timeout: 10)
      ctx.capture(w, "sign-in-redirect-popup")

      // 2. A bank: the site's "Log in" is its app's, a one-page app on another site, signed in there.
      try await ctx.loadFixture(b, "/popup/leftover.html")
      _ = try await ctx.js(b, "document.getElementById('open-app-sign-in').click(), true", userGesture: true)
      try await ctx.waitUntil("the app's sign-in shows in Peek", timeout: 5) { peek() != nil }
      let appSignIn = try ctx.unwrap(peek(), "app sign-in Peek")
      ctx.expect(app.runtime.isPeek(appSignIn), "Peek")
      try await ctx.waitForJS(appSignIn, "location.pathname === '/popup/signin/app-login.html' && window.__ready === true", timeout: 10)
      try await Task.sleep(for: .milliseconds(400))
      await E2EInput.click(at: try await ctx.windowPoint(for: "#log-in", handle: appSignIn), in: w)
      try await ctx.waitUntil("signed in, the Peek is gone", timeout: LeftoverPages.signInGrace + 6) { peek() == nil }
      // The Peek's own page is the pinned page's now: what the app kept only in that page stays.
      ctx.expect(app.runtime.browser(for: tab) === appSignIn, "the locked page is the Peek's page")
      b = try ctx.unwrap(app.runtime.browser(for: tab), "the locked page's browser")
      try await ctx.waitForJS(b, "location.pathname === '/popup/app-home.html' && window.__signedIn === true", timeout: 10)
      let tabSession = try await ctx.js(b, "sessionStorage.getItem('e2eTabSession')").string
      ctx.expectEqual(tabSession, "1", "signed in with what the app kept only in that page (its sessionStorage)")
      ctx.expect(ctx.children(d, ws, of: page).isEmpty, "no page added: the locked page went to the app, signed in")
      ctx.expect(ctx.isDisplayed(d, w, page), "and is shown")
      ctx.capture(w, "sign-in-peek-signed-in")

      // 3. Slack's: the site's own sign-in on its own site loads in the pinned page itself.
      try await ctx.loadFixture(b, "/popup/leftover.html")
      try await Task.sleep(for: .milliseconds(400))
      // A real click: the page navigates away while a script's click would still be waiting for its answer.
      await E2EInput.click(at: try await ctx.windowPoint(for: "#open-own-sign-in", handle: b), in: w)
      try await ctx.waitForJS(b, "location.pathname === '/popup/signin/app-login.html' && window.__ready === true", timeout: 10)
      ctx.expect(peek() == nil, "no Peek, no pop-up")
      ctx.expect(ctx.children(d, ws, of: page).isEmpty, "no page added")
      ctx.capture(w, "sign-in-in-place")

      // 4. The same "Log in" in a favorite (a Grafana login link in Slack): the favorite stays on its site, and the
      // signed-in app opens as a page of its own.
      try await ctx.loadFixture(b, "/popup/leftover.html")
      tab.pinned = false
      let favoriteLinksOn = app.preferences.peekFavoriteLinks
      app.preferences.peekFavoriteLinks = true
      UISuites.isolatePrivateFavoriteFixtures(ctx, app)
      let favorites = Set(app.library.allFavorites.map(\.id))
      let home = try ctx.unwrap(tab.workspace, "the page's workspace")
      ctx.onCleanup {
        app.preferences.peekFavoriteLinks = favoriteLinksOn
        if tab.isFavorite { app.actions.unfavorite(tab, into: home) }
        UISuites.removeFavorites(app, except: favorites)
      }
      try ctx.require(app.actions.makeFavorite(tab), "the page pinned as an applet",
                      "\(app.actions.favoritePlacesLeft) applet places left")
      app.actions.goToFavorite(tab)
      try await Task.sleep(for: .milliseconds(400))
      _ = try await ctx.js(b, "document.getElementById('open-app-sign-in').click(), true", userGesture: true)
      try await ctx.waitUntil("the app's sign-in shows in Peek over the applet", timeout: 5) { peek() != nil }
      let favoriteSignIn = try ctx.unwrap(peek(), "applet's sign-in Peek")
      ctx.expect(app.runtime.isPeek(favoriteSignIn), "Peek")
      try await ctx.waitForJS(favoriteSignIn, "location.pathname === '/popup/signin/app-login.html' && window.__ready === true", timeout: 10)
      try await Task.sleep(for: .milliseconds(400))
      await E2EInput.click(at: try await ctx.windowPoint(for: "#log-in", handle: favoriteSignIn), in: w)
      try await ctx.waitUntil("signed in, the Peek is gone", timeout: LeftoverPages.signInGrace + 6) { peek() == nil }
      @MainActor func appPage() -> BrowserTab? {
        app.library.workspaces.flatMap(\.tabs).first { $0.url?.path == "/popup/app-home.html" && !$0.isFavorite }
      }
      try await ctx.waitUntil("the signed-in app, a page of its own", timeout: 5) { appPage() != nil }
      let signedInPage = try ctx.unwrap(appPage(), "signed-in page")
      ctx.expect(app.runtime.browser(for: signedInPage) === favoriteSignIn, "with the Peek's browser")
      try await ctx.waitForJS(favoriteSignIn, "window.__signedIn === true", timeout: 5)
      ctx.expect(ctx.isDisplayed(d, w, signedInPage.id.uuidString), "and shown")
      let favoritePath = try await ctx.js(b, "location.pathname").string
      ctx.expectEqual(favoritePath, "/popup/leftover.html", "the applet stays on its site")
      ctx.capture(w, "sign-in-applet-page")
    }

    s.test("leftover pages: another app's link no app opens leaves the page, and the site's web fallback runs; a click says no app opens it; typed, it fails as a page",
           timeout: 180, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let link = "dew-no-app-e2e://send/?to=1"
      try ctx.require(NSWorkspace.shared.urlForApplication(toOpen: URL(string: link)!) == nil, "no app opens \(link) here")
      let page = try ctx.fixture("/popup/app-link-fallback.html", ["to": link, "launch": "load"])
      let t = try await ctx.workspace(d, "No app", tree: [("load", []), ("click", []), ("own", []), ("blank", []), ("typed", []),
                                                             ("redirected", []), ("clickedVia", [])])
      @MainActor func open(_ name: String) async throws -> any BrowserHandle {
        try await ctx.clickRow(d, w, t[name])
        let b = try await ctx.readyBrowser(d, w, t[name], fixtureReady: false)
        try await ctx.loadFixture(b, "/popup/leftover.html")
        return b
      }
      @MainActor func errorCard() -> Bool { E2EViewFrames.frame("content.errorPage", in: w) != nil }
      @MainActor func noAppToasts() -> [Toast] { app.toasts.visibleToasts.filter { $0.id == TabRuntime.noAppToastID } }
      @MainActor func toastTitles() -> String { app.toasts.visibleToasts.map(\.title).joined(separator: ", ") }
      // The person's click: a toast says no app opens it (one, however many clicks). Cleared after, for the next step.
      @MainActor func saysNoApp(_ shot: String) async throws {
        try await ctx.waitUntil("No app on your Mac opens this link", timeout: 5) { !noAppToasts().isEmpty }
        let toast = noAppToasts()[0]
        ctx.expectEqual(toast.title, "No app on your Mac opens this link", "the toast's words")
        ctx.expect(toast.action == nil, "no button on it", toast.action?.title ?? "-")
        ctx.expect(toast.showsDismissButton, "its ✕")
        ctx.expect(!toast.sticky, "it goes away by itself")
        await ctx.sleep(0.5)   // it draws
        ctx.capture(w, shot)
        app.toasts.dismiss(id: TabRuntime.noAppToastID)
      }
      @MainActor func saysNothing(_ why: String) { ctx.expect(noAppToasts().isEmpty, why, toastTitles()) }
      @MainActor func loadError(_ name: String) -> Int? {
        UUID(uuidString: t[name]).flatMap { app.library.tab(withID: $0) }?.liveState.loadState.error?.code
      }
      // The page's own fallback shows once no app took the link (a second on): the page is still there to show it.
      @MainActor func staysWithFallback(_ name: String, _ b: any BrowserHandle, _ shot: String) async throws {
        @MainActor func fallback() async -> Bool {
          (try? await ctx.js(b, "document.documentElement.dataset.fallback === 'shown'")) == .bool(true)
        }
        var shown = false
        for _ in 0..<30 where !shown {
          await ctx.sleep(0.2)
          shown = await fallback()
        }
        ctx.capture(w, shot)
        ctx.expect(shown, "the site's fallback shows")
        ctx.expect(!errorCard(), "no error over the page")
        ctx.expect(loadError(name) == nil, "no failed load", "\(loadError(name).map(String.init) ?? "-")")
        ctx.expectEqual(b.state.url?.path, "/popup/app-link-fallback.html", "the page stays")
      }

      try await ctx.step("the page opens the link by itself after a redirect: it stays, and offers its web version") {
        let b = try await open("load")
        b.load(try ctx.fixture("/redirect", ["to": page.absoluteString]))
        try await staysWithFallback("load", b, "no-app-link-on-load")
        saysNothing("the page's own script: no toast")
      }

      try await ctx.step("a click leads there through a redirect, and the page then opens the link by itself: the same, with no toast") {
        let b = try await open("click")
        let via = try ctx.fixture("/redirect", ["to": page.absoluteString]).absoluteString
        _ = try await ctx.js(b, "(function(){var a=document.createElement('a');a.href=\(ctx.jsString(via));"
                             + "document.body.appendChild(a);a.click();return true})()", userGesture: true)
        try await staysWithFallback("click", b, "no-app-link-after-click")
        saysNothing("the page's own script after the click's redirect: no toast")
      }

      try await ctx.step("a click on the page's own app link: the page stays, and a toast says no app opens it") {
        let b = try await open("own")
        b.load(try ctx.fixture("/popup/app-link-fallback.html", ["to": link]))
        try await ctx.waitForJS(b, "window.__ready === true", timeout: 5)
        _ = try await ctx.js(b, "document.getElementById('open-app').click(), true", userGesture: true)
        try await staysWithFallback("own", b, "no-app-link-clicked")
        try await saysNoApp("no-app-link-clicked-toast")
        // A second click takes the first one's place.
        _ = try await ctx.js(b, "document.getElementById('open-app').click(), true", userGesture: true)
        _ = try await ctx.js(b, "document.getElementById('open-app').click(), true", userGesture: true)
        try await ctx.waitUntil("the toast again", timeout: 5) { !noAppToasts().isEmpty }
        await ctx.sleep(0.5)
        ctx.expectEqual(noAppToasts().count, 1, "clicked again: one toast, not two")
        app.toasts.dismiss(id: TabRuntime.noAppToastID)
      }

      try await ctx.step("a click on a link the server sends on to the app link: the page stays, and a toast says no app opens it") {
        let b = try await open("clickedVia")
        let via = try ctx.fixture("/redirect", ["to": link]).absoluteString
        _ = try await ctx.js(b, "(function(){var a=document.createElement('a');a.href=\(ctx.jsString(via));"
                             + "document.body.appendChild(a);a.click();return true})()", userGesture: true)
        try await saysNoApp("no-app-link-clicked-via-redirect-toast")
        ctx.expect(!errorCard(), "no error over the page")
        ctx.expect(loadError("clickedVia") == nil, "no failed load", "\(loadError("clickedVia").map(String.init) ?? "-")")
        ctx.expectEqual(b.state.url?.path, "/popup/leftover.html", "the page stays")
      }

      try await ctx.step("a new page opened for the link alone has nothing to keep: it fails as a page and says why") {
        let b = try await open("blank")
        _ = try await ctx.js(b, "(function(){var a=document.createElement('a');a.href=\(ctx.jsString(link));a.target='_blank';"
                             + "document.body.appendChild(a);a.click();return true})()", userGesture: true)
        try await ctx.waitUntil("the new page", timeout: 5) { ctx.children(d, t.ws, of: t["blank"]).count == 1 }
        let child = ctx.children(d, t.ws, of: t["blank"])[0]
        try await ctx.waitUntil("Dew can't open this page, in the new page", timeout: 6) {
          UUID(uuidString: child).flatMap { app.library.tab(withID: $0) }?.liveState.loadState.error?.code
            == ErrorPageContent.NetError.unknownURLScheme
        }
        await ctx.sleep(1.0)   // the card draws
        ctx.capture(w, "no-app-link-new-page")
        saysNothing("the card says it: no toast")
      }

      try await ctx.step("typed, the same link fails as a page and says why") {
        let b = try await open("typed")
        b.load(URL(string: link)!)
        try await ctx.waitUntil("Dew can't open this page", timeout: 6) { errorCard() }
        ctx.expectEqual(loadError("typed"), ErrorPageContent.NetError.unknownURLScheme, "an unknown scheme")
        ctx.capture(w, "no-app-link-typed")
        saysNothing("typed: the card says it, no toast")
        // Reload clears the card and loads the failed address again (as a reload): it fails again, card and all.
        b.reload(ignoringCache: false)
        await ctx.sleep(1.5)
        ctx.expect(errorCard(), "reloaded, the card shows again")
        ctx.expectEqual(loadError("typed"), ErrorPageContent.NetError.unknownURLScheme, "reloaded, an unknown scheme again")
        ctx.capture(w, "no-app-link-typed-reloaded")
        saysNothing("reloaded: the card says it, no toast")
      }

      try await ctx.step("Dew's own load that the server sends on to the link, over a page: it fails as a page and says why") {
        let b = try await open("redirected")
        b.load(try ctx.fixture("/redirect", ["to": link]))
        try await ctx.waitUntil("Dew can't open this page", timeout: 6) { errorCard() }
        ctx.expectEqual(loadError("redirected"), ErrorPageContent.NetError.unknownURLScheme, "an unknown scheme")
        await ctx.sleep(1.0)   // the card draws
        ctx.capture(w, "no-app-link-typed-redirected")
        saysNothing("Dew's own load: the card says it, no toast")
      }
    }
  }
}
