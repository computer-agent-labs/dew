import AppKit
import DewCore
import DewEngine

/// `dew://extensions` is Chromium's extension management page under Dew's name (`EnginePages`): typed as `dew://`,
/// `chrome://` or SigmaOS's `sigma://`, the page is Chromium's and the page keeps (and the top bar shows) `dew://`.
extension UISuites {
  func addDewPagesTests(_ s: E2ESuite) {
    s.test("dew pages: dew://extensions, chrome://extensions and sigma://extensions open Chromium's extensions page as dew://extensions",
           timeout: 60, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Dew pages", tree: [("page", [])])
      let id = tree["page"]
      try await ctx.clickRow(d, w, id)
      let b = try await ctx.readyBrowser(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")

      // As the command bar's Go to reads what's typed. Each step's page differs from the last one's (its path), so the
      // check can't pass on the previous page. Chromium's page drops an unknown `?id=` once it loads: that last step
      // checks the address kept when it's typed.
      let steps: [(typed: String, shown: String, path: String?)] = [
        ("dew://extensions", "dew://extensions", "/"), ("sigma://extensions/shortcuts", "dew://extensions/shortcuts", "/shortcuts"),
        ("chrome://extensions", "dew://extensions", "/"), ("chrome://extensions/?id=abc", "dew://extensions/?id=abc", nil),
      ]
      for step in steps {
        let url = try ctx.unwrap(SearchNavigation.url(for: step.typed, engine: .google, forceSearch: false), "address for \(step.typed)")
        app.runtime.navigate(tab, to: url)
        ctx.expect(tab.url?.absoluteString == step.shown, "typed \(step.typed): the page keeps \(step.shown)", "\(tab.url?.absoluteString ?? "nil")")
        guard let path = step.path else { continue }
        let page = try await ctx.waitForJS(b, "location.protocol === 'chrome:' && location.host === 'extensions' && location.pathname === '\(path)' " +
                                           "&& !!document.querySelector('extensions-manager')", timeout: 10)
        ctx.expect(page == .bool(true), "typed \(step.typed): Chromium's extensions page", "\(page)")
        try await ctx.waitUntil("typed \(step.typed): the engine reports \(step.shown)", timeout: 5) { b.state.url?.absoluteString == step.shown }
        ctx.expect(tab.url?.absoluteString == step.shown, "typed \(step.typed): the top bar shows \(step.shown) once loaded",
                   "\(tab.url?.absoluteString ?? "nil")")
      }
      let page = try await ctx.waitForJS(b, "!!document.querySelector('extensions-manager')", timeout: 10)
      ctx.expect(page == .bool(true), "typed chrome://extensions/?id=abc: Chromium's extensions page", "\(page)")
    }

    s.test("dew pages: a web page can't open dew://extensions, in a new tab or in itself", timeout: 60,
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Dew pages from a page", tree: [("page", [])])
      let id = tree["page"]
      try await ctx.clickRow(d, w, id)
      let b = try await ctx.readyBrowser(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
      let own = tab.url
      let before = Set(app.library.workspaces.flatMap(\.tabs).map(\.id))
      ctx.onCleanup { for t in app.library.workspaces.flatMap(\.tabs) where !before.contains(t.id) { await d.e2eCloseTab(id: t.id.uuidString) } }

      _ = try await ctx.js(b, "window.open('dew://extensions'), 1", userGesture: true)
      _ = try await ctx.js(b, """
        (() => { const a = document.createElement('a'); a.href = 'dew://extensions/?id=x'; a.target = '_blank';
                 document.body.append(a); a.click(); return 1 })()
        """, userGesture: true)
      // A page it opens at a web address that redirects there: the redirect is refused in that page, which never
      // commits, and the page doesn't keep the address it was sent to.
      let redirect = try ctx.fixture("/redirect", ["to": "dew://extensions"])
      _ = try await ctx.js(b, "window.open(\(ctx.jsString(redirect.absoluteString))), 1", userGesture: true)
      _ = try await ctx.js(b, "location.href = 'dew://extensions', 1", userGesture: true)
      await ctx.sleep(2)
      let opened = app.library.workspaces.flatMap(\.tabs).filter { !before.contains($0.id) }
      ctx.log("pages the page opened: \(opened.map { $0.url?.absoluteString ?? "nil" })")
      ctx.expect(!opened.contains { EnginePages.isEnginePage($0.url) }, "no page it opened keeps dew://extensions",
                 "\(opened.map { $0.url?.absoluteString ?? "nil" })")
      ctx.expect(!opened.contains { app.runtime.browser(for: $0)?.state.url.map(EnginePages.isEnginePage) == true },
                 "none of them shows it")
      ctx.expect(tab.url == own, "the page itself keeps its address", "\(tab.url?.absoluteString ?? "nil")")
      ctx.expect(b.state.url == own, "and shows its own page", "\(b.state.url?.absoluteString ?? "nil")")
    }

    // Chromium pages that abort the browser process (`DewBlockedPages.h`) fail like a page that doesn't exist: Chromium's
    // URL blocklist turns them away, its error page is a history entry at their address with Dew's "can't open this
    // page" card over it, and the page before it unloads. Every spelling Chromium reads as one, every way to one: typed,
    // sent, a new or restored page, a page's own navigation or window, an extension's tab, incognito, a mini-window.
    // lens-overlay (which aborts Dew before any blocklist is asked) opens as its chrome:// stand-in. Dew still runs.
    s.test("dew pages: Chromium pages that quit Dew fail like a page that doesn't exist, with Dew's card, in history",
           timeout: 240, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let f = try ctx.unwrap(ctx.fixtures, "fixtures")
      let tree = try await ctx.workspace(d, "Blocked Chromium pages", tree: [("page", [])])
      let id = tree["page"]
      try await ctx.clickRow(d, w, id)
      let b = try await ctx.readyBrowser(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
      let code = Int(DewBlockedPageNetError)
      let before = Set(app.library.workspaces.flatMap(\.tabs).map(\.id))
      ctx.onCleanup { for t in app.library.workspaces.flatMap(\.tabs) where !before.contains(t.id) { app.actions.removeTab(t, canUndo: false) } }
      @MainActor func newTabs() -> [BrowserTab] { app.library.workspaces.flatMap(\.tabs).filter { !before.contains($0.id) } }

      // Failed at chrome://<host> (any path or query), Dew's card on the page, Chromium's error page in the engine.
      @MainActor func fails(_ what: String, _ h: any BrowserHandle, _ t: BrowserTab, host: String) async throws {
        try await ctx.waitUntil("\(what): Dew's card for chrome://\(host)", timeout: 8) {
          h.state.lastError?.code == code && h.state.lastError?.failedURL?.host == host && !h.state.isLoading
            && t.liveState.loadState.error?.code == code
        }
        let failed = h.state.lastError?.failedURL
        ctx.expect(failed?.scheme == "chrome", "\(what): the address is chrome://\(host)", "\(failed?.absoluteString ?? "nil")")
        ctx.expect(h.state.url?.host == host, "\(what): the engine is at it", "\(h.state.url?.absoluteString ?? "nil")")
        let doc = try await ctx.js(h, "location.href")
        ctx.expect(doc == .string("chrome-error://chromewebdata/"), "\(what): Chromium's error page, not the page", "\(doc)")
      }
      @MainActor func showsPage(_ what: String, _ url: URL) async throws {
        try await ctx.waitUntil("\(what): \(url.absoluteString)", timeout: 8) {
          b.state.url == url && b.state.lastError == nil && tab.liveState.loadState.error == nil && !b.state.isLoading
        }
        let doc = try await ctx.js(b, "location.href")
        ctx.expect(doc == .string(url.absoluteString), "\(what): the page itself, live", "\(doc)")
      }

      // A history entry like any failed load: the page before it unloads (its sound and timers stop, no back-forward
      // cache), Back is that page again, Forward and Reload the error again.
      let a = try ctx.fixture("/tab", ["n": "a"])
      app.runtime.navigate(tab, to: a)
      try await showsPage("a web page", a)
      await f.clearReport("blocked.alive")
      await f.clearReport("blocked.hide")
      _ = try await ctx.js(b, """
        (() => {
          let n = 0;
          setInterval(() => fetch('/__report?key=blocked.alive', {method: 'POST', body: String(++n)}).catch(() => {}), 100);
          addEventListener('pagehide', e => navigator.sendBeacon('/__report?key=blocked.hide', 'persisted=' + e.persisted));
          const c = new AudioContext(), o = c.createOscillator(), g = c.createGain();
          g.gain.value = 0.02; o.connect(g); g.connect(c.destination); o.start();
          return true;
        })()
        """, userGesture: true)
      try await ctx.waitUntil("the page plays a sound", timeout: 5) { b.state.isAudible }
      let history = try ctx.unwrap(URL(string: "chrome://history-sync-optin"), "history-sync-optin")
      app.runtime.navigate(tab, to: history)
      try await fails("typed over a page", b, tab, host: "history-sync-optin")
      ctx.expect(app.runtime.canGoBack(tab), "Back is on: the page before it is in history")
      try await ctx.waitUntil("the page before it is silent", timeout: 5) { !b.state.isAudible }
      let hidden = await f.report("blocked.hide")
      ctx.expect(hidden == .string("persisted=false"), "the page before it unloaded, not kept in the back-forward cache", "\(hidden)")
      let ticks = await f.report("blocked.alive")
      await ctx.sleep(1)
      let later = await f.report("blocked.alive")
      ctx.expect(ticks == later && ticks != .null, "its timers stopped", "\(ticks) then \(later)")
      app.runtime.goBack(tab)
      try await showsPage("Back", a)
      ctx.expect(b.state.canGoForward, "Forward is on")
      app.runtime.goForward(tab)
      try await fails("Forward", b, tab, host: "history-sync-optin")
      app.runtime.reload(tab)
      await ctx.sleep(1)
      try await fails("Reload", b, tab, host: "history-sync-optin")
      await ctx.sleep(0.5)  // the card's spring-in
      ctx.capture(w, "blocked page card typed")

      // Typed (as the command bar's Go to reads it) or sent as it is (`dew open`, Dew Agent, sync): every page, in the
      // spellings Chromium reads as it. lens-overlay opens as chrome://lens-overlay.
      @MainActor func host(_ page: String) -> String { URL(string: page)?.host ?? "" }
      var spellings: [(address: String, host: String, typed: Bool)] = []
      for (i, page) in DewBlockedEnginePageAddresses().enumerated() {
        spellings.append(([page, page.uppercased() + "/?from=e2e", page + "/#f"][i % 3], host(page), i % 2 == 0))
      }
      spellings += [("chrome:sync-confirmation", "sync-confirmation", true), ("about:signout-confirmation", "signout-confirmation", true),
                    ("view-source:chrome://profile-customization", "profile-customization", true),
                    ("chrome://%68istory-sync-optin", "history-sync-optin", false), ("chrome-untrusted:lens-overlay", "lens-overlay", false),
                    ("CHROME-UNTRUSTED://Lens-Overlay/x?y", "lens-overlay", false),
                    ("view-source:chrome-untrusted://lens-overlay", "lens-overlay", false)]
      for s in spellings {
        let url = s.typed ? SearchNavigation.url(for: s.address, engine: .google, forceSearch: false) : URL(string: s.address)
        app.runtime.navigate(tab, to: try ctx.unwrap(url, "address for \(s.address)"))
        try await fails(s.typed ? "typed \(s.address)" : "sent \(s.address)", b, tab, host: s.host)
      }

      // A new page on one (`dew open` into a new page, sync), and a page whose browser is made when it's shown (a restored
      // page): no page before it.
      for page in ["chrome://sync-confirmation", "chrome-untrusted://lens-overlay"] {
        let newID = await d.e2eCreateTab(url: try ctx.unwrap(URL(string: page), page), workspaceID: tree.ws, parentID: nil, select: true)
        let newTab = try ctx.unwrap(UUID(uuidString: newID).flatMap { app.library.tab(withID: $0) }, "new page")
        try await ctx.waitUntil("its browser", timeout: 10) { d.e2eBrowser(tabID: newID) != nil }
        let nb = try ctx.unwrap(d.e2eBrowser(tabID: newID), "new page's browser")
        try await fails("a new page on \(page)", nb, newTab, host: host(page))
        ctx.expect(!app.runtime.canGoBack(newTab), "\(page) as a new page: no Back")
        if page == "chrome://sync-confirmation" {
          await ctx.sleep(0.5)
          ctx.capture(w, "blocked page card new page")
        }
      }
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == tree.ws }, "workspace")
      let restored = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.unwrap(URL(string: "chrome://profile-customization"), "p"),
                                                          switchToTab: true), "restored page")
      app.runtime.ensureBrowser(for: restored)
      try await ctx.waitUntil("the restored page's browser", timeout: 10) { d.e2eBrowser(tabID: restored.id.uuidString) != nil }
      try await fails("a restored page", try ctx.unwrap(d.e2eBrowser(tabID: restored.id.uuidString), "restored browser"), restored,
                      host: "profile-customization")
      await d.e2eSelectTab(id: id)

      // A Chromium page's own navigation and window: an error entry like any, and a new page holding the error.
      let version = try ctx.unwrap(URL(string: "chrome://version"), "version")
      app.runtime.navigate(tab, to: version)
      _ = try await ctx.waitForJS(b, "location.href.startsWith('chrome://version') && document.readyState === 'complete'", timeout: 10)
      _ = try await ctx.js(b, "location.href = 'chrome://signin-dice-web-intercept.top-chrome', 1", userGesture: true)
      try await fails("chrome://version's own navigation", b, tab, host: "signin-dice-web-intercept.top-chrome")
      app.runtime.goBack(tab)
      try await ctx.waitUntil("Back: chrome://version", timeout: 8) {
        b.state.url?.host == "version" && b.state.lastError == nil && !b.state.isLoading
      }
      let opened = Set(newTabs().map(\.id))
      _ = try await ctx.js(b, "window.open('chrome://unexportable-keys-internals'), 1", userGesture: true)
      try await ctx.waitUntil("chrome://version's window: a new page", timeout: 8) { newTabs().contains { !opened.contains($0.id) } }
      let popup = try ctx.unwrap(newTabs().first { !opened.contains($0.id) }, "window page")
      try await fails("chrome://version's window", try ctx.unwrap(d.e2eBrowser(tabID: popup.id.uuidString), "window browser"), popup,
                      host: "unexportable-keys-internals")
      await d.e2eSelectTab(id: id)

      // An extension's chrome.tabs.create: Chrome makes the tab itself, Dew adopts it as a page.
      _ = try await ctx.probeExtension()
      let c = try ctx.fixture("/tab", ["n": "extension"])
      app.runtime.navigate(tab, to: c)
      try await showsPage("the extension's page", c)
      _ = try await ctx.waitForJS(b, "document.documentElement.getAttribute('data-dewprobe') === 'cs-ran'", timeout: 15)
      let beforeExtension = Set(newTabs().map(\.id))
      _ = try await ctx.js(b, "(window.postMessage({type: 'dewprobe-request', what: 'open-tab', url: 'chrome://bluetooth-internals'}, '*'), true)")
      try await ctx.waitUntil("the extension's tab: a new page", timeout: 15) { newTabs().contains { !beforeExtension.contains($0.id) } }
      let extensionTab = try ctx.unwrap(newTabs().first { !beforeExtension.contains($0.id) }, "extension tab")
      try await ctx.waitUntil("its browser", timeout: 10) { d.e2eBrowser(tabID: extensionTab.id.uuidString) != nil }
      try await fails("an extension's tabs.create", try ctx.unwrap(d.e2eBrowser(tabID: extensionTab.id.uuidString), "extension tab browser"),
                      extensionTab, host: "bluetooth-internals")
      await d.e2eSelectTab(id: id)

      // Incognito: its profile has the blocklist too.
      let from = try ctx.unwrap(app.currentWorkspace, "current workspace")
      let incognito = app.actions.createPrivateWorkspace()
      let privateTab = try ctx.unwrap(app.actions.createTab(in: incognito, url: history, switchToTab: true), "incognito page")
      app.runtime.ensureBrowser(for: privateTab)
      try await ctx.waitUntil("the incognito page's browser", timeout: 10) { d.e2eBrowser(tabID: privateTab.id.uuidString) != nil }
      try await fails("incognito", try ctx.unwrap(d.e2eBrowser(tabID: privateTab.id.uuidString), "incognito browser"), privateTab,
                      host: "history-sync-optin")
      app.actions.goToWorkspace(from)
      app.actions.removeTab(privateTab, canUndo: false)

      // A mini-window draws Dew's card too, not Chromium's "Your organization doesn't allow you to view this site".
      guard !OpenInWorkspaceUseCase.externalLinkPlan(for: try ctx.fixture("/tab"), in: app.library).closePopOut else {
        ctx.expect(false, "a mini-window to try: this profile opens links from other apps in the main window")
        return
      }
      let (_, miniTab, mini) = try await ctx.externalMiniWindow(d, "/tab", makeKey: false)  // drawn whether key or not
      let mb = try ctx.unwrap(d.e2eBrowser(tabID: miniTab.id.uuidString), "mini-window browser")
      try await ctx.waitUntil("the mini-window's page loaded", timeout: 10) { !mb.state.isLoading && mb.state.lastError == nil }
      await ctx.sleep(0.5)
      // Dew's card in the mini-window's page: its emoji and accent button colour the middle of the page, where Chromium's
      // grey error page (and the pale page before it) has nothing colourful. Counted on the window's own capture.
      @MainActor func colourfulPoints(_ image: CGImage?) -> Int {
        guard let image else { return -1 }
        let scale = CGFloat(image.width) / mini.frame.width
        var count = 0
        for x in stride(from: mini.frame.width * 0.3, to: mini.frame.width * 0.7, by: 3) {
          for y in stride(from: mini.frame.height * 0.3, to: mini.frame.height * 0.85, by: 3) {
            guard let p = E2ECapture.pixel(image, atTopLeftPoint: CGPoint(x: x, y: y), scale: scale) else { continue }
            if max(p.r, p.g, p.b) - min(p.r, p.g, p.b) > 90 { count += 1 }
          }
        }
        return count
      }
      let pageBefore = colourfulPoints(E2ECapture.windowImage(mini))
      app.runtime.navigate(miniTab, to: try ctx.unwrap(URL(string: "chrome://managed-user-profile-notice"), "managed-user-profile-notice"))
      try await fails("in a mini-window", mb, miniTab, host: "managed-user-profile-notice")
      ctx.expect(ErrorPageContent.showsInMiniWindow(code: code), "the mini-window draws Dew's card for it")
      await ctx.sleep(1)  // the card's spring-in
      let withCard = colourfulPoints(ctx.capture(mini, "blocked page card mini-window"))
      ctx.log("mini-window: \(pageBefore) colourful points on the page before, \(withCard) with the card")
      ctx.expect(pageBefore >= 0 && pageBefore < 5 && withCard >= 20, "Dew's card shows in the mini-window",
                 "\(pageBefore) before, \(withCard) with the card")

      // Dew still loads pages.
      let after = try ctx.fixture("/tab", ["n": "after"])
      app.runtime.navigate(tab, to: after)
      try await showsPage("a web page again", after)
    }
  }
}
