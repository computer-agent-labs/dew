#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// A site with no secure version (http only): its http address is tried over https first and, when the site has none,
/// the page shows Dew's warning for an insecure site ("This site isn't secure", Go back / Continue to site), never
/// Chrome's own HTTPS-First dialog (a Chrome window of its own over a blank page), in the main window, a mini-window or
/// another app's link. Continue to site lets the host's http through in that profile, on both engines' pages; a private
/// page asks again. The sites are badssl.com's http-only ones, whose https addresses send the browser back to http
/// (Chromium's own example of such a site): without the internet the test doesn't run. Without Chromium patch 0103 the
/// engine's own dialog is off and the block is the plain error card: the test checks no Chrome window shows, then ENV.
/// Under the warning the title pill has no "Not secure" tag, and the site's settings say Not secure, with no certificate.
extension UISuites {
  func addHttpOnlySiteTests(_ s: E2ESuite) {
    s.test("http-only site: a link to it, an address typed for it and another app's link show Dew's insecure-site warning and no Chrome dialog, in the main window and a mini-window; Continue to site lets it through on both engines' pages, a private page asks again",
           timeout: 300, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let site = try ctx.unwrap(URL(string: "http://http.badssl.com/"), "http-only site")
      let linkSite = try ctx.unwrap(URL(string: "http://http-login.badssl.com/"), "another http-only site")
      let webKitSite = try ctx.unwrap(URL(string: "http://http-textarea.badssl.com/"), "a third http-only site")
      guard await HttpOnlySiteE2E.online() else { try ctx.envBlocked("badssl.com unreachable (no internet)") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let patched = DewEngineCore.httpsFirstAsksEmbedderSupported()
      let tree = try await ctx.workspace(d, "Http only", tree: [("main", []), ("mini", [])],
                                         urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html")])

      /// Opens `url` in the tab from a link on its page (a click's navigation) or as an address (`typed`), and waits
      /// for the load to end.
      @MainActor func open(_ url: URL, _ tab: BrowserTab, typed: Bool, label: String) async throws {
        let browser = try ctx.unwrap(app.runtime.browser(for: tab), "\(label) browser")
        if typed {
          app.runtime.navigate(tab, to: url)
        } else {
          _ = try await ctx.js(browser, "(location.href = \(ctx.jsString(url.absoluteString)), 'sent')", userGesture: true)
        }
        try await ctx.waitUntil("\(label): the site's load ended", timeout: 30) {
          let state = app.runtime.browser(for: tab)?.state
          return state?.isLoading == false && (state?.documentURL?.host() == url.host() || tab.liveState.loadState.error != nil)
        }
        await ctx.sleep(1.5)  // a dialog Chromium shows once the navigation finished, and its appearance
      }

      /// The tab shows Dew's warning for `url` (no Chrome window over it, the address bar at `url`), or (`warns` false)
      /// the site's http page.
      @MainActor func expectWarning(_ tab: BrowserTab, _ url: URL, warns: Bool, in window: NSWindow?, label: String) {
        let state = app.runtime.browser(for: tab)?.state
        let error = tab.liveState.loadState.error
        let chrome = HttpOnlySiteE2E.chromeWindows()
        ctx.log("\(label): document \(state?.documentURL?.absoluteString ?? "nil"), address \(state?.url?.absoluteString ?? "nil"), "
                  + "error \(error.map { "\($0.code) httpsFirst \($0.httpsFirst)" } ?? "none"), "
                  + "Chrome windows \(chrome.map { "\(NSStringFromClass(type(of: $0))) \(NSStringFromRect($0.frame))" })")
        if let window { ctx.capture(window, "http-only-site-\(label)") }
        ctx.expect(chrome.isEmpty, "\(label): no Chrome window over the page", "\(chrome.count) shown")
        if warns {
          ctx.expect(error?.httpsFirst == true, "\(label): Dew's insecure-site warning", error.map { "\($0.code)" } ?? "no error")
          ctx.expectEqual(error?.failedURL?.host(), url.host(), "\(label): the warning is for the site")
          ctx.expectEqual(state?.url?.host(), url.host(), "\(label): the address bar shows the site")
          ctx.expect(state?.isSecure == false, "\(label): not shown as secure")
          let content = ErrorPageContent.make(code: error?.code ?? 0, url: error?.failedURL, canGoBack: app.runtime.canGoBack(tab),
                                              seed: 1, httpsFirst: error?.httpsFirst == true)
          ctx.expectEqual(content?.title, "This site isn't secure", "\(label): its title")
          ctx.expectEqual(content?.proceed, .continueToSite, "\(label): Continue to site")
        } else {
          ctx.expectEqual(error?.code, nil, "\(label): no card")
          ctx.expectEqual(state?.documentURL?.scheme, "http", "\(label): the site's http page")
          ctx.expectEqual(state?.documentURL?.host(), url.host(), "\(label): the site itself")
        }
      }

      let main = try ctx.unwrap(UUID(uuidString: tree["main"]).flatMap { app.library.tab(withID: $0) }, "main tab")
      try await ctx.clickRow(d, w, tree["main"])
      _ = try await ctx.readyBrowser(d, w, tree["main"])

      guard patched else {
        // A stock engine: Chrome's dialog is off, and the block is the plain error card.
        try await open(site, main, typed: false, label: "stock-link")
        let chrome = HttpOnlySiteE2E.chromeWindows()
        let stockError = main.liveState.loadState.error
        ctx.log("stock-link: document \(app.runtime.browser(for: main)?.state.documentURL?.absoluteString ?? "nil"), "
                  + "error \(stockError.map { "\($0.code) at \($0.failedURL?.absoluteString ?? "nil")" } ?? "none")")
        ctx.capture(w, "http-only-site-stock-link")
        ctx.expect(chrome.isEmpty, "stock engine: no Chrome window over the page", "\(chrome.count) shown")
        ctx.expectEqual(stockError?.code, -20, "stock engine: Dew's card for the block, over Chromium's own page")
        ctx.expect(main.liveState.loadState.error?.httpsFirst != true, "stock engine: not Dew's insecure-site warning")
        try ctx.envBlocked("this engine doesn't ask Dew about HTTPS-First (no Chromium patch 0103)")
      }

      // The main window: a link on a page, then the address typed. Each is the warning (nothing continued yet).
      try await open(site, main, typed: false, label: "main-link")
      expectWarning(main, site, warns: true, in: w, label: "main-link")
      // The warning says it: no "Not secure" tag beside it, and the site's settings say Not secure in its words, with no
      // certificate to show (there's none).
      ctx.expect(PageProfileTag.connection(main, app: app) == nil && E2EViewFrames.frame("topbar.connectionTag", in: w) == nil,
                 "main-link: no tag beside the warning")
      let settings = try await ConnectionSpec.siteSettings(ctx, w, main)
      ctx.expectEqual(settings.title, "Not secure", "main-link: the Connection line")
      ctx.expectEqual(settings.detail, ErrorPageContent.insecureSiteDescription(host: site.host()), "main-link: the warning's words")
      ctx.expect(!settings.showsCertificate, "main-link: no Show certificate")
      E2EWindowHelpers.captureWithPopovers(ctx, w, "http-only-site-main-link-connection")
      settings.close()
      app.runtime.navigate(main, to: try ctx.fixture("/nav/a.html", ["via": "http-only-back"]))
      try await ctx.waitUntil("main: back on a page", timeout: 10) { main.liveState.loadState == .loaded(nil) }
      try await open(site, main, typed: true, label: "main-typed")
      expectWarning(main, site, warns: true, in: w, label: "main-typed")

      // A mini-window: the same, then Continue to site there.
      let mini = tree["mini"]
      try await ctx.clickRow(d, w, mini)
      _ = try await ctx.readyBrowser(d, w, mini)
      let miniTab = try ctx.unwrap(UUID(uuidString: mini).flatMap { app.library.tab(withID: $0) }, "mini tab")
      await d.e2eOpenMiniWindow(tabID: mini)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: mini) != nil }
      let miniWindow = try ctx.unwrap(d.e2eMiniWindow(tabID: mini), "mini-window")
      ctx.env.registerOwnWindow(miniWindow)
      ctx.onCleanup { if miniTab.liveState.miniWindowID != nil { app.effects.returnFromMiniWindow(miniTab) } }
      miniWindow.makeKeyAndOrderFront(nil)
      try await open(site, miniTab, typed: false, label: "mini-link")
      expectWarning(miniTab, site, warns: true, in: d.e2eMiniWindow(tabID: mini), label: "mini-link")
      app.runtime.navigate(miniTab, to: try ctx.fixture("/nav/b.html", ["via": "http-only-back"]))
      try await ctx.waitUntil("mini: back on a page", timeout: 10) { miniTab.liveState.loadState == .loaded(nil) }
      try await open(site, miniTab, typed: true, label: "mini-typed")
      expectWarning(miniTab, site, warns: true, in: d.e2eMiniWindow(tabID: mini), label: "mini-typed")

      let failed = try ctx.unwrap(miniTab.liveState.loadState.error?.failedURL, "the warning's address")
      app.runtime.continueToInsecureSite(miniTab, url: failed)  // the warning's Continue to site
      try await ctx.waitUntil("mini: Continue to site loads the site", timeout: 30) {
        let state = app.runtime.browser(for: miniTab)?.state
        return miniTab.liveState.loadState.error == nil && state?.isLoading == false && state?.documentURL?.host() == site.host()
      }
      await ctx.sleep(0.8)
      expectWarning(miniTab, site, warns: false, in: d.e2eMiniWindow(tabID: mini), label: "mini-continued")

      // The same host again, in the main window's page (the same profile): no warning.
      try await open(site, main, typed: true, label: "main-again")
      expectWarning(main, site, warns: false, in: w, label: "main-again")

      // Another app's link to another http-only site: its preview mini-window has the warning.
      delegate.open(linkSite)
      try await ctx.waitUntil("the link's page is in a link mini-window", timeout: 10) {
        app.effects.miniWindows.externalTabs.contains { $0.url?.host() == linkSite.host() }
      }
      let linked = try ctx.unwrap(app.effects.miniWindows.externalTabs.first { $0.url?.host() == linkSite.host() }, "the link's page")
      let linkedWindow = d.e2eMiniWindow(tabID: linked.id.uuidString)
      if let linkedWindow { ctx.env.registerOwnWindow(linkedWindow) }
      ctx.onCleanup { app.actions.removeTab(linked, canUndo: false) }
      try await ctx.waitUntil("other-app: the site's load ended", timeout: 30) {
        linked.liveState.loadState.error != nil || app.runtime.browser(for: linked)?.state.documentURL?.host() == linkSite.host()
      }
      await ctx.sleep(1.5)
      expectWarning(linked, linkSite, warns: true, in: linkedWindow, label: "other-app-link")

      // A private page asks again, though the site was continued to in the workspace's profile.
      let priv = try await ctx.openBrowser(site, profile: .incognito(id: "http-only-private"))
      try await ctx.waitUntil("private: the site's load ended", timeout: 30) { !priv.state.isLoading }
      await ctx.sleep(1.5)
      ctx.expect(priv.state.lastError?.httpsFirst == true, "private: the warning again",
                 priv.state.lastError.map { "\($0.code)" } ?? "no error, \(priv.state.documentURL?.absoluteString ?? "nil")")
      ctx.expect(HttpOnlySiteE2E.chromeWindows().isEmpty, "private: no Chrome window")

      // A site that has an https page and sends it to an http-only one: no Chrome window, whatever it ends on.
      let neverSSL = try ctx.unwrap(URL(string: "http://neverssl.com/"), "neverssl")
      try await open(neverSSL, main, typed: true, label: "neverssl")
      await ctx.sleep(3)  // its script goes on to an http address of its own
      let never = app.runtime.browser(for: main)?.state
      ctx.log("neverssl: document \(never?.documentURL?.absoluteString ?? "nil"), "
                + "error \(main.liveState.loadState.error.map { "\($0.code) httpsFirst \($0.httpsFirst)" } ?? "none")")
      ctx.capture(w, "http-only-site-neverssl")
      ctx.expect(HttpOnlySiteE2E.chromeWindows().isEmpty, "neverssl: no Chrome window")
      if let error = main.liveState.loadState.error, error.code == -20 {
        ctx.expect(error.httpsFirst, "neverssl: a block is Dew's insecure-site warning")
      }

      // WebKit pages (macOS 15.2 and later): the host continued to on a Chromium page goes through; another host has
      // the same warning, and its Continue to site lets it through on Chromium pages too.
      guard #available(macOS 15.2, *) else {
        ctx.log("webkit: macOS before 15.2 tries no https first: not checked")
        return
      }
      let webKit = try await ctx.openBrowser(try ctx.fixture("/nav/a.html", ["via": "http-only-webkit"]), pageEngine: .webkit)
      try ctx.require(webKit.handle.pageEngine == .webkit, "a WebKit page")
      @MainActor func webKitOpen(_ url: URL, label: String) async throws {
        _ = try await ctx.js(webKit.handle, "(location.href = \(ctx.jsString(url.absoluteString)), 'sent')", userGesture: true)
        try await ctx.waitUntil("\(label): the site's load ended", timeout: 30) {
          !webKit.state.isLoading && (webKit.state.documentURL?.host() == url.host() || webKit.state.lastError != nil)
        }
        ctx.log("\(label): document \(webKit.state.documentURL?.absoluteString ?? "nil"), address \(webKit.state.url?.absoluteString ?? "nil"), "
                  + "error \(webKit.state.lastError.map { "\($0.code) httpsFirst \($0.httpsFirst)" } ?? "none")")
      }
      try await webKitOpen(site, label: "webkit-continued")
      ctx.expectEqual(webKit.state.lastError?.code, nil, "webkit: a host continued to on a Chromium page goes through")
      ctx.expectEqual(webKit.state.documentURL?.scheme, "http", "webkit: its http page")
      // From a page of another site: WebKit tries no https for a link from an http page to its own site (badssl.com's
      // other hosts here), whatever the policy asks.
      let other = try ctx.fixture("/nav/b.html", ["via": "http-only-webkit"])
      webKit.handle.load(other)
      try await ctx.waitForLoad(webKit, url: other)
      try await webKitOpen(webKitSite, label: "webkit-new")
      ctx.expect(webKit.state.lastError?.httpsFirst == true, "webkit: the insecure-site warning",
                 webKit.state.lastError.map { "\($0.code)" } ?? "no error")
      ctx.expectEqual(webKit.state.url?.host(), webKitSite.host(), "webkit: the address bar shows the site")
      webKit.handle.continueToInsecureSite(try ctx.unwrap(webKit.state.lastError?.failedURL, "webkit: the warning's address"))
      try await ctx.waitUntil("webkit: Continue to site loads the site", timeout: 30) {
        webKit.state.lastError == nil && !webKit.state.isLoading && webKit.state.documentURL?.host() == webKitSite.host()
      }
      ctx.expectEqual(webKit.state.documentURL?.scheme, "http", "webkit: the site's http page after Continue to site")
      try await open(webKitSite, main, typed: true, label: "chromium-after-webkit")
      expectWarning(main, webKitSite, warns: false, in: w, label: "chromium-after-webkit")

      // The app's own WebKit pages (WebKit routing lists the hosts): the same warning in the main window and a
      // mini-window, by link and typed, and the site after Continue to site. Hosts no step above let through.
      let webKitLink = try ctx.unwrap(URL(string: "http://http-dynamic-login.badssl.com/"), "webkit link site")
      let webKitTyped = try ctx.unwrap(URL(string: "http://http-credit-card.badssl.com/"), "webkit typed site")
      let webKitMini = try ctx.unwrap(URL(string: "http://http-password.badssl.com/"), "webkit mini-window site")
      let unresolved = try ctx.unwrap(URL(string: "http://dew-e2e-no-such-host.example.com/"), "a name that doesn't resolve")
      _ = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
      for site in [webKitLink, webKitTyped, webKitMini, unresolved] { if let host = site.host() { DRMRouteMatcher.e2eHosts.insert(host) } }
      let (wkTab, wkPage) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/drm/plain.html", query: ["via": "http-only"])
      try ctx.require(wkPage.pageEngine == .webkit, "an app WebKit page")
      try await open(webKitLink, wkTab, typed: false, label: "webkit-main-link")
      expectWarning(wkTab, webKitLink, warns: true, in: w, label: "webkit-main-link")
      try await open(webKitTyped, wkTab, typed: true, label: "webkit-main-typed")
      expectWarning(wkTab, webKitTyped, warns: true, in: w, label: "webkit-main-typed")
      app.runtime.continueToInsecureSite(wkTab, url: try ctx.unwrap(wkTab.liveState.loadState.error?.failedURL, "webkit warning's address"))
      try await ctx.waitUntil("webkit main: Continue to site loads the site", timeout: 30) {
        let state = app.runtime.browser(for: wkTab)?.state
        return wkTab.liveState.loadState.error == nil && state?.isLoading == false && state?.documentURL?.host() == webKitTyped.host()
      }
      await ctx.sleep(0.8)
      expectWarning(wkTab, webKitTyped, warns: false, in: w, label: "webkit-main-continued")
      ctx.expectEqual(app.runtime.browser(for: wkTab)?.pageEngine, .webkit, "webkit main: still a WebKit page")

      // A name that doesn't resolve: its https try fails saying nothing about the site, so the card is the failure's
      // own, at the http address asked for, and its Try Again starts the https try again (not https directly).
      try await open(unresolved, wkTab, typed: true, label: "webkit-unresolved")
      let unresolvedCard = wkTab.liveState.loadState.error
      ctx.log("webkit-unresolved: error \(unresolvedCard.map { "\($0.code) at \($0.failedURL?.absoluteString ?? "nil")" } ?? "none")")
      ctx.expectEqual(unresolvedCard?.httpsFirst, false, "webkit-unresolved: its own card, not the warning")
      ctx.expectEqual(unresolvedCard?.failedURL, unresolved, "webkit-unresolved: the card is for the http address asked for")
      let failures = app.runtime.browser(for: wkTab)?.state.loadFailureCount ?? 0
      app.runtime.browser(for: wkTab)?.retryFailedLoad()
      try await ctx.waitUntil("webkit-unresolved: Try Again fails again", timeout: 30) {
        (app.runtime.browser(for: wkTab)?.state.loadFailureCount ?? 0) > failures && app.runtime.browser(for: wkTab)?.state.isLoading == false
      }
      let retried = wkTab.liveState.loadState.error
      ctx.log("webkit-unresolved-retry: error \(retried.map { "\($0.code) at \($0.failedURL?.absoluteString ?? "nil")" } ?? "none")")
      ctx.expectEqual(retried?.httpsFirst, false, "webkit-unresolved-retry: its own card")
      ctx.expectEqual(retried?.failedURL, unresolved, "webkit-unresolved-retry: still at the http address")

      let (wkMiniTab, _) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/drm/plain.html", query: ["via": "http-only-mini"])
      let wkMiniID = wkMiniTab.id.uuidString
      await d.e2eOpenMiniWindow(tabID: wkMiniID)
      try await ctx.waitUntil("webkit mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: wkMiniID) != nil }
      let wkMiniWindow = try ctx.unwrap(d.e2eMiniWindow(tabID: wkMiniID), "webkit mini-window")
      ctx.env.registerOwnWindow(wkMiniWindow)
      ctx.onCleanup { if wkMiniTab.liveState.miniWindowID != nil { app.effects.returnFromMiniWindow(wkMiniTab) } }
      try await open(webKitMini, wkMiniTab, typed: true, label: "webkit-mini-typed")
      expectWarning(wkMiniTab, webKitMini, warns: true, in: d.e2eMiniWindow(tabID: wkMiniID), label: "webkit-mini-typed")
      app.runtime.continueToInsecureSite(wkMiniTab, url: try ctx.unwrap(wkMiniTab.liveState.loadState.error?.failedURL, "webkit mini warning's address"))
      try await ctx.waitUntil("webkit mini: Continue to site loads the site", timeout: 30) {
        let state = app.runtime.browser(for: wkMiniTab)?.state
        return wkMiniTab.liveState.loadState.error == nil && state?.isLoading == false && state?.documentURL?.host() == webKitMini.host()
      }
      await ctx.sleep(0.8)
      expectWarning(wkMiniTab, webKitMini, warns: false, in: d.e2eMiniWindow(tabID: wkMiniID), label: "webkit-mini-continued")
    }
  }
}

enum HttpOnlySiteE2E {
  /// Whether badssl.com answers (over https: the app's own requests can't use http), so a run without the internet
  /// says so instead of failing.
  static func online() async -> Bool {
    guard let site = URL(string: "https://badssl.com/") else { return false }
    var request = URLRequest(url: site, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
    request.httpMethod = "HEAD"
    guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
    return (response as? HTTPURLResponse)?.statusCode != nil
  }

  /// Chromium's own Views windows on screen (a dialog, a bubble), leaving out the hidden windows Dew's pages live in.
  @MainActor static func chromeWindows() -> [NSWindow] {
    NSApp.windows.filter {
      NSStringFromClass(type(of: $0)).hasPrefix("NativeWidgetMac") && $0.isVisible && !DewEngineBootstrap.isGhostWindow($0)
    }
  }
}
