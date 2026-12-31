#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// `dew://extensions` is Chromium's extension management page under Dew's name (`EnginePages`): typed as `dew://` or
/// `chrome://`, the page is Chromium's and the page keeps (and the top bar shows) `dew://`.
extension UISuites {
  func addDewPagesTests(_ s: E2ESuite) {
    s.test("dew pages: dew://extensions and chrome://extensions open Chromium's extensions page as dew://extensions",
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
        ("dew://extensions", "dew://extensions", "/"), ("dew://extensions/shortcuts", "dew://extensions/shortcuts", "/shortcuts"),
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
      _ = await ctx.poll(timeout: 2) { tab.url != own || b.state.url != own }
      let opened = app.library.workspaces.flatMap(\.tabs).filter { !before.contains($0.id) }
      ctx.log("pages the page opened: \(opened.map { $0.url?.absoluteString ?? "nil" })")
      ctx.expect(!opened.contains { EnginePages.isEnginePage($0.url) }, "no page it opened keeps dew://extensions",
                 "\(opened.map { $0.url?.absoluteString ?? "nil" })")
      ctx.expect(!opened.contains { app.runtime.browser(for: $0)?.state.url.map(EnginePages.isEnginePage) == true },
                 "none of them shows it")
      ctx.expect(tab.url == own, "the page itself keeps its address", "\(tab.url?.absoluteString ?? "nil")")
      ctx.expect(b.state.url == own, "and shows its own page", "\(b.state.url?.absoluteString ?? "nil")")
    }

    // Chromium opens it in a normal window whatever profile asks, so the person's goes to the normal workspace used last,
    // whichever way they open it, and the private page they were on stays as it was.
    s.test("dew pages: dew://extensions opened in an incognito workspace opens in the last normal one", timeout: 120,
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      ctx.onCleanup { system.env.modals.dismiss() }
      _ = try await ctx.workspace(d, "Used before", tree: [("a", [])])
      let last = try await ctx.workspace(d, "Used last", tree: [("b", [])])
      try await ctx.clickRow(d, w, last["b"])
      let normal = try ctx.unwrap(app.currentWorkspace, "the normal workspace")
      try ctx.require(normal.id.uuidString == last.ws, "the last one made is in front")
      let incognito = app.actions.createPrivateWorkspace()
      ctx.onCleanup {
        app.actions.goToWorkspace(normal)
        if app.library.contains(incognito) { app.actions.deleteWorkspace(incognito, undoable: false) }
      }
      let site = try ctx.fixture("/tab", ["n": "private"])
      let tab = try ctx.unwrap(app.actions.createTab(in: incognito, url: site, switchToTab: true), "a private page")
      try await ctx.waitUntil("the private page loads", timeout: 10) {
        d.e2eBrowser(tabID: tab.id.uuidString).map { $0.state.url == site && !$0.state.isLoading } == true
      }
      let extensions = try ctx.unwrap(URL(string: "dew://extensions"), "the address")

      /// Picks what the bar highlights for `text`, as Enter does.
      @MainActor func enter(_ text: String, in model: LazySearchModel) throws {
        model.searchText = text
        model.perform(try ctx.unwrap(model.selectedOption, "a row for \(text)"))
      }
      /// Opens it with `open`, from the incognito workspace: one page, in the normal workspace, in its profile.
      @MainActor func check(_ way: String, _ open: @MainActor () async throws -> Void) async throws {
        app.actions.goToWorkspace(incognito, opensNewPage: false)
        app.actions.goToTab(tab)
        let before = Set(app.library.allTabs.map(\.id))
        @MainActor func made() -> [BrowserTab] { app.library.allTabs.filter { !before.contains($0.id) } }
        try await open()
        try await ctx.waitUntil("\(way): the page opens in the normal workspace", timeout: 10) {
          app.currentWorkspace === normal && normal.primaryTab.map { made().contains($0) && $0.url == extensions } == true
        }
        let page = try ctx.unwrap(normal.primaryTab, "\(way): its page")
        try await ctx.waitUntil("\(way): its browser", timeout: 10) { d.e2eBrowser(tabID: page.id.uuidString) != nil }
        let b = try ctx.unwrap(d.e2eBrowser(tabID: page.id.uuidString), "\(way): its browser")
        let loaded = try await ctx.waitForJS(b, "!!document.querySelector('extensions-manager')", timeout: 10)
        ctx.expect(loaded == .bool(true), "\(way): Chromium's extensions page", "\(loaded)")
        ctx.expect(!b.profile.isIncognito, "\(way): in the normal workspace's profile")
        await ctx.sleep(1)   // a second page, from Chromium's own hand-off, would come after the load
        ctx.expect(made().map(\.id) == [page.id], "\(way): the only new page, and no empty one left behind",
                   made().map { "\($0.url?.absoluteString ?? "nil") private: \($0.isPrivatePage)" }.joined(separator: ", "))
        ctx.expect(incognito.tabs.map(\.id) == [tab.id] && tab.url == site, "\(way): the private page keeps its address",
                   tab.url?.absoluteString ?? "nil")
        ctx.expect(d.e2eBrowser(tabID: tab.id.uuidString)?.state.url == site, "\(way): and shows its site")
        app.actions.removeTab(page, canUndo: false)
      }

      try await check("typed over a website") {
        try enter("dew://extensions", in: LazySearchModel(env: system.env, request: LazySearchRequest(
          text: site.absoluteString, modifiers: .here, isPrivate: true, tabID: tab.id, workspaceID: incognito.id)))
      }
      try await check("typed in Lazy Search") {
        try enter("chrome://extensions", in: LazySearchModel(env: system.env))
      }
      for keepsEmptyPages in [false, true] {
        let saved = app.preferences.multipleEmptyPages
        defer { app.preferences.multipleEmptyPages = saved }
        app.preferences.multipleEmptyPages = keepsEmptyPages
        try await check("typed in a New Page\(keepsEmptyPages ? ", with empty pages kept" : "")") {
          system.env.modals.dismiss()
          _ = try ctx.unwrap(app.actions.newPage(), "a New Page")
          try await ctx.waitUntil("its search", timeout: 5) { system.currentLazySearchModel != nil }
          try enter("dew://extensions", in: try ctx.unwrap(system.currentLazySearchModel, "its search"))
        }
      }
      // What Dew's own buttons, menus and commands open pages with.
      try await check("a button's or a command's") { app.createTab(url: extensions, options: TabOpenOptions()) }

      // From an incognito workspace with nothing but a New Page: it closes, as leaving it does.
      let empty = app.actions.createPrivateWorkspace()
      ctx.onCleanup { if app.library.contains(empty) { app.actions.deleteWorkspace(empty, undoable: false) } }
      let newPage = try ctx.unwrap(app.actions.newPage(in: empty, openCommandBar: false), "its New Page")
      app.navigate(tabID: newPage.id, to: extensions)
      ctx.expect(app.currentWorkspace === normal && normal.primaryTab?.url == extensions, "from an empty one: opened in the normal workspace")
      ctx.expect(!app.library.contains(empty), "and the empty incognito workspace closes")
      if let page = normal.primaryTab, page.url == extensions { app.actions.removeTab(page, canUndo: false) }
    }

    // The pages Chromium never opens in incognito (`DewPageNeverOffTheRecord`): a private page made on one was left with no
    // tab, and Dew quit. It fails with Dew's card at its address, and so does one already on a website, with nothing
    // opened in a normal workspace. `dew://extensions` does when it isn't the person's (a page restored, an agent's).
    s.test("dew pages: a new private page on dew://extensions or another page Chromium keeps out of incognito shows Dew's card",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let from = try ctx.unwrap(app.currentWorkspace, "current workspace")
      let incognito = app.actions.createPrivateWorkspace()
      ctx.onCleanup {
        app.actions.goToWorkspace(from)
        for t in incognito.tabs { app.actions.removeTab(t, canUndo: false) }
      }
      let code = Int(DewBlockedPageNetError)
      for address in ["dew://extensions", "dew://extensions/?id=abc", "view-source:chrome://extensions", "chrome://settings", "about:settings",
                      "chrome://history", "chrome://help", "chrome://apps", "chrome://password-manager", "chrome://chrome-signin"] {
        let url = try ctx.unwrap(SearchNavigation.url(for: address, engine: .google, forceSearch: false), "address for \(address)")
        // As a restore makes one: not through the person's `createTab`.
        let tab = try ctx.unwrap(app.actions.createTab(in: incognito, url: url, switchToTab: true), "private page on \(address)")
        let id = tab.id
        try await ctx.waitUntil("\(address): Dew's card", timeout: 10) {
          guard let b = d.e2eBrowser(tabID: id.uuidString) else { return false }
          return b.state.lastError?.code == code && !b.state.isLoading && tab.liveState.loadState.error?.code == code
        }
        ctx.expect(tab.isPrivatePage, "\(address): still a private page")
        ctx.expect(tab.url == url, "\(address): the page keeps its address", "\(tab.url?.absoluteString ?? "nil")")
        let b = try ctx.unwrap(d.e2eBrowser(tabID: id.uuidString), "browser")
        if ["dew", "chrome"].contains(url.scheme) {
          ctx.expect(b.state.title == url.absoluteString, "\(address): titled with it", b.state.title)
          let card = ErrorPageContent.make(code: code, url: b.state.lastError?.failedURL, canGoBack: false, seed: 1)?.text ?? "nil"
          ctx.expect(card.contains("\"\(url.scheme ?? "")://\""), "\(address): and its card says how it starts", card)
        }
        if address == "dew://extensions" {
          let site = try ctx.fixture("/tab", ["n": "private"])
          app.runtime.navigate(tab, to: site)
          try await ctx.waitUntil("a website typed there opens in the private page", timeout: 10) {
            b.state.url == site && b.state.lastError == nil && !b.state.isLoading && tab.isPrivatePage
          }
          let pages = Set(app.library.allTabs.map(\.id))
          for sent in ["dew://extensions", "chrome://settings", "chrome://history"] {
            let to = try ctx.unwrap(URL(string: sent), "address")
            if sent == address {
              // As every `dew` command runs (`DewCommands.markedRun`).
              DewCaller.$current.withValue(DewCaller(command: "navigate", identity: nil)) { app.navigate(tabID: id, to: to) }
            } else {
              app.navigate(tabID: id, to: to)
            }
            try await ctx.waitUntil("\(sent), sent from the website: Dew's card", timeout: 10) {
              b.state.lastError?.code == code && !b.state.isLoading && b.state.url == to && tab.url == to
            }
            await ctx.sleep(1)   // Chromium's own page in a normal workspace would come after
            ctx.expect(app.currentWorkspace === incognito, "\(sent): the incognito workspace stays in front")
            ctx.expect(Set(app.library.allTabs.map(\.id)) == pages, "\(sent): no page opens elsewhere")
            ctx.expect(b.state.canGoBack, "\(sent): Back goes to the website")
            app.runtime.goBack(tab)
            try await ctx.waitUntil("\(sent): the website again", timeout: 10) { b.state.url == site && b.state.lastError == nil && !b.state.isLoading }
          }
        }
      }
    }

    // Chromium pages that abort the browser process (`DewBlockedPages.h`) fail like a page that doesn't exist: Chromium's
    // URL blocklist turns them away, its error page is a history entry at their address with Dew's "can't open this
    // page" card over it, and the page before it unloads. Every spelling Chromium reads as one, every way to one: typed,
    // sent, a new or restored page, a page's own navigation or window, an extension's tab, incognito, a mini-window.
    // lens-overlay (which aborts Dew before any blocklist is asked) opens as Dew's stand-in, and keeps the address it was
    // given. Dew still runs.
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

      // Failed at chrome://<host> (any path or query), or at `shown` itself when it opened Dew's stand-in: Dew's card on
      // the page, Chromium's error page in the engine.
      @MainActor func fails(_ what: String, _ h: any BrowserHandle, _ t: BrowserTab, host: String, shown: URL? = nil) async throws {
        try await ctx.waitUntil("\(what): Dew's card for \(shown?.absoluteString ?? "chrome://" + host)", timeout: 8) {
          h.state.lastError?.code == code && !h.state.isLoading && t.liveState.loadState.error?.code == code
            && (shown.map { h.state.lastError?.failedURL == $0 } ?? (h.state.lastError?.failedURL?.host == host))
        }
        let failed = h.state.lastError?.failedURL
        if let shown {
          ctx.expect(h.state.url == shown, "\(what): the engine reports the address it was given", "\(h.state.url?.absoluteString ?? "nil")")
          ctx.expect(!(h.state.title ?? "").contains("dew-blocked"), "\(what): and titles it so", h.state.title ?? "nil")
        } else {
          ctx.expect(failed?.scheme == "chrome", "\(what): the address is chrome://\(host)", "\(failed?.absoluteString ?? "nil")")
          ctx.expect(h.state.url?.host == host, "\(what): the engine is at it", "\(h.state.url?.absoluteString ?? "nil")")
        }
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
      // Real timer: ten of the page's 100 ms ticks.
      _ = await ctx.poll(timeout: 1, interval: 0.2) { await f.report("blocked.alive") != ticks }
      let later = await f.report("blocked.alive")
      ctx.expect(ticks == later && ticks != .null, "its timers stopped", "\(ticks) then \(later)")
      app.runtime.goBack(tab)
      try await showsPage("Back", a)
      ctx.expect(b.state.canGoForward, "Forward is on")
      app.runtime.goForward(tab)
      try await fails("Forward", b, tab, host: "history-sync-optin")
      app.runtime.reload(tab)
      _ = await ctx.poll(timeout: 1) { b.state.isLoading || b.state.lastError == nil }
      try await fails("Reload", b, tab, host: "history-sync-optin")
      try await self.windowAtRest(ctx, "the card settled", in: w)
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
        let url = try ctx.unwrap(s.typed ? SearchNavigation.url(for: s.address, engine: .google, forceSearch: false) : URL(string: s.address),
                                 "address for \(s.address)")
        app.runtime.navigate(tab, to: url)
        try await fails(s.typed ? "typed \(s.address)" : "sent \(s.address)", b, tab, host: s.host,
                        shown: s.host == "lens-overlay" ? url : nil)
      }

      // A new page on one (`dew open` into a new page, sync), and a page whose browser is made when it's shown (a restored
      // page): no page before it.
      for page in ["chrome://sync-confirmation", "chrome-untrusted://lens-overlay"] {
        let newID = await d.e2eCreateTab(url: try ctx.unwrap(URL(string: page), page), workspaceID: tree.ws, parentID: nil, select: true)
        let newTab = try ctx.unwrap(UUID(uuidString: newID).flatMap { app.library.tab(withID: $0) }, "new page")
        try await ctx.waitUntil("its browser", timeout: 10) { d.e2eBrowser(tabID: newID) != nil }
        let nb = try ctx.unwrap(d.e2eBrowser(tabID: newID), "new page's browser")
        try await fails("a new page on \(page)", nb, newTab, host: host(page), shown: page.hasPrefix("chrome-untrusted:") ? URL(string: page) : nil)
        ctx.expect(!app.runtime.canGoBack(newTab), "\(page) as a new page: no Back")
        if page == "chrome://sync-confirmation" {
          try await self.windowAtRest(ctx, "the card settled", in: w)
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

      // A Chromium page's own navigation and window (chrome://extensions, the one Chromium page a person opens): an error
      // entry like any, and a new page holding the error.
      let extensions = try ctx.unwrap(URL(string: "chrome://extensions"), "extensions")
      app.runtime.navigate(tab, to: extensions)
      _ = try await ctx.waitForJS(b, "location.href.startsWith('chrome://extensions') && document.readyState === 'complete'", timeout: 10)
      _ = try await ctx.js(b, "location.href = 'chrome://signin-dice-web-intercept.top-chrome', 1", userGesture: true)
      try await fails("chrome://extensions' own navigation", b, tab, host: "signin-dice-web-intercept.top-chrome")
      app.runtime.goBack(tab)
      try await ctx.waitUntil("Back: chrome://extensions", timeout: 8) {
        b.state.url?.host == "extensions" && b.state.lastError == nil && !b.state.isLoading
      }
      let opened = Set(newTabs().map(\.id))
      _ = try await ctx.js(b, "window.open('chrome://unexportable-keys-internals'), 1", userGesture: true)
      try await ctx.waitUntil("chrome://extensions' window: a new page", timeout: 8) { newTabs().contains { !opened.contains($0.id) } }
      let popup = try ctx.unwrap(newTabs().first { !opened.contains($0.id) }, "window page")
      try await fails("chrome://extensions' window", try ctx.unwrap(d.e2eBrowser(tabID: popup.id.uuidString), "window browser"), popup,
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
      // Tips off while it shows: the first link from another app's tip (orange) would lie in the middle the colors are
      // counted in, as colorful as the card.
      let tipsOn = app.preferences.enableNudges
      ctx.onCleanup { app.preferences.enableNudges = tipsOn }
      app.preferences.enableNudges = false
      let (_, miniTab, mini) = try await ctx.externalMiniWindow(d, "/tab", makeKey: false)  // drawn whether key or not
      let mb = try ctx.unwrap(d.e2eBrowser(tabID: miniTab.id.uuidString), "mini-window browser")
      try await ctx.waitUntil("the mini-window's page loaded", timeout: 10) { !mb.state.isLoading && mb.state.lastError == nil }
      try await self.windowAtRest(ctx, "the mini-window settled", in: mini)
      // Dew's card in the mini-window's page: its emoji and accent button color the middle of the page, where Chromium's
      // gray error page (and the pale page before it) has nothing colorful. Counted on the window's own capture.
      @MainActor func colorfulPoints(_ image: CGImage?) -> Int {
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
      let pageBefore = colorfulPoints(E2ECapture.windowImage(mini))
      app.runtime.navigate(miniTab, to: try ctx.unwrap(URL(string: "chrome://managed-user-profile-notice"), "managed-user-profile-notice"))
      try await fails("in a mini-window", mb, miniTab, host: "managed-user-profile-notice")
      try await self.windowAtRest(ctx, "the card settled in the mini-window", in: mini)
      _ = await ctx.poll(timeout: 1, interval: 0.1) { colorfulPoints(E2ECapture.windowImage(mini)) >= 20 }
      let withCard = colorfulPoints(ctx.capture(mini, "blocked page card mini-window"))
      ctx.log("mini-window: \(pageBefore) colorful points on the page before, \(withCard) with the card")
      ctx.expect(pageBefore >= 0 && pageBefore < 5 && withCard >= 20, "Dew's card shows in the mini-window",
                 "\(pageBefore) before, \(withCard) with the card")

      // Dew still loads pages.
      let after = try ctx.fixture("/tab", ["n": "after"])
      app.runtime.navigate(tab, to: after)
      try await showsPage("a web page again", after)
    }

    // Dew's Acknowledgements page (`dew://acknowledgements`): the licenses read at build time from the CEF
    // the app links, the Swift packages and Licenses (`Acknowledgements.deflate`), and the sources of the
    // currency rates Dew has. From the Dew menu (under About Dew) and the command bar; drawn by Dew, never in the engine.
    s.test("dew pages: dew://acknowledgements lists Dew's, Convex's, CEF's and Chromium's licenses and the rates' sources",
           timeout: 300, requires: [.shellDriver, .commandDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let backend = try E2EDew.backend(ctx)
      ctx.onCleanup {
        for tab in system.env.context.tabs where DewPage.page(tab.url) == .acknowledgements {
          system.env.context.closeTab(tab.id, source: .app, stackUndo: false, userInitiated: false, canUndo: false)
        }
      }
      _ = await backend.currencyRates.refreshIfDue(force: true)

      // What the build put in the app: every section, nothing short.
      let data = try ctx.unwrap(Acknowledgements.bundled(), "the app's Acknowledgements.deflate")
      ctx.expectEqual(data.sections.map(\.id), ["dew", "convex", "cef", "chromium"], "its sections")
      let dew = data.sections.first { $0.id == "dew" }?.entries ?? []
      ctx.expect(Set(["Sparkle", "GRDB", "SQLCipher", "Convex Swift", "HSLuv", "Public Suffix List"]).isSubset(of: Set(dew.map(\.name))),
                 "Dew's packages, ported code and data", dew.map(\.name).joined(separator: ", "))
      ctx.expect(dew.allSatisfy { !data.texts(of: $0).joined().isEmpty }, "each with its license")
      let convex = data.sections.first { $0.id == "convex" }?.entries ?? []
      ctx.expect(convex.count >= 100 && convex.contains { $0.name == "tokio" } && convex.contains { $0.name == "rustls" },
                 "the Rust crates in Convex's library", "\(convex.count)")
      let cef = data.sections.first { $0.id == "cef" }?.entries.first
      ctx.expect(cef.map { data.texts(of: $0).joined().contains("Marshall A. Greenblatt") } ?? false, "CEF's own license")
      let chromium = data.sections.first { $0.id == "chromium" }?.entries ?? []
      ctx.expect(chromium.count >= 300 && chromium.contains { $0.name == "ffmpeg" } && chromium.contains { $0.name == "The Chromium Project" },
                 "Chromium's components, from CEF's credits", "\(chromium.count)")

      try await ctx.step("the Dew menu has it under About Dew, and opens the page") {
        let items = system.env.menuBarModel().menus.first { $0.title == "Dew" }?.items.map(\.id) ?? []
        ctx.expect(items.contains(CommandID.openAcknowledgements.rawValue), "in the Dew menu", items.joined(separator: ", "))
        system.env.performMenuCommand(.openAcknowledgements, keyEvent: nil)
        try await ctx.waitUntil("the page in front", timeout: 5) { app.currentWorkspace?.primaryTab?.dewPage == .acknowledgements }
        ctx.expectEqual(app.currentWorkspace?.primaryTab?.url?.absoluteString, "dew://acknowledgements", "its address")
        ctx.expectEqual(app.currentWorkspace?.primaryTab?.userFacingTitle, "Acknowledgements", "its title")
        ctx.expect(app.currentWorkspace?.primaryTab?.liveState.hasBrowser == false, "never loaded in the engine")
        _ = try await ctx.visibleControl("acknowledgements.section.dew", in: w, "Dew's components", timeout: 5)
        try await self.windowAtRest(ctx, "the page settled", in: w)
        ctx.capture(w, "acknowledgements-page")
      }

      try await ctx.step("a row opens to its license") {
        let sparkle = try ctx.unwrap(dew.first { $0.name == "Sparkle" }, "Sparkle's row")
        let row = try await ctx.visibleControl("acknowledgements.row.\(sparkle.id)", in: w, "Sparkle's row")
        await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
        // Its license is taller than the window: under the row, not scrolled to (the row stays where it was clicked).
        try await ctx.waitUntil("Sparkle's license under its row", timeout: 3) {
          E2EViewFrames.frame("acknowledgements.open.\(sparkle.id)", in: w) != nil
        }
        try await self.windowAtRest(ctx, "the license settled", in: w)
        ctx.capture(w, "acknowledgements-row-open")
        let again = try ctx.unwrap(E2EViewFrames.visibleFrame("acknowledgements.row.\(sparkle.id)", in: w), "Sparkle's row, still in sight")
        await E2EInput.click(at: NSPoint(x: again.midX, y: again.midY), in: w)
        try await ctx.waitUntil("closed again", timeout: 3) { E2EViewFrames.frame("acknowledgements.open.\(sparkle.id)", in: w) == nil }
      }

      try await ctx.step("the currency rates' sources: each one, what its terms ask, and the pegs") {
        let rates = CurrencyAcknowledgements(backend.currencyRates.rates)
        let ids = rates.sources.map(\.id) + (rates.pegs.isEmpty ? [] : ["pegs"])
        ctx.expect(rates.sources.count >= 2 && !rates.pegs.isEmpty, "the mock's sources and its peg", ids.joined(separator: ", "))
        ctx.expect(rates.sources.first { $0.id == "hmrc" }?.notice?.contains("Open Government Licence v3.0") == true, "OGL's statement")
        // Each closed at first, like a license, with VoiceOver's Collapsed; a click opens it.
        for id in ids {
          _ = try await ctx.visibleControl("acknowledgements.row.rates.\(id)", in: w, "\(id)'s row", scrollingIn: "acknowledgements.page")
          ctx.expect(E2EViewFrames.frame("acknowledgements.rates.\(id)", in: w) == nil, "\(id): closed at first")
        }
        try await self.windowAtRest(ctx, "the rows settled", in: w)
        ctx.capture(w, "acknowledgements-currency-closed")
        for id in ids {
          let row = try await ctx.visibleControl("acknowledgements.row.rates.\(id)", in: w, "\(id)'s row")
          await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
          try await ctx.waitUntil("\(id): open", timeout: 3) { E2EViewFrames.frame("acknowledgements.rates.\(id)", in: w) != nil }
        }
        _ = try await ctx.visibleControl("acknowledgements.section.currency", in: w, "the currency section")
        try await self.windowAtRest(ctx, "the sources settled", in: w)
        ctx.capture(w, "acknowledgements-currency")
      }

      // The longest licenses (ScreenAI's 721,000 characters as one Text would freeze Dew for minutes): each
      // opens at once and the page scrolls through it without a stall: 0.8 of a screen per wheel step, so every line
      // passes through sight. On a loaded Mac rows can be laid out only after the next step, so the target can go by
      // unseen: once a row after it (`later`) shows and it doesn't, back up a quarter of a screen at a time instead.
      @MainActor func scrollDown(to id: String, later: ArraySlice<Acknowledgements.Entry>,
                                 steps: Int) async -> (reached: Bool, slowest: TimeInterval) {
        let laterRows = later.map { "acknowledgements.row.\($0.id)" }
        var slowest: TimeInterval = 0
        var back = false
        for _ in 0..<steps where E2EViewFrames.visibleFrame(id, in: w) == nil {
          guard let page = E2EViewFrames.frame("acknowledgements.page", in: w) else { break }
          back = back || laterRows.contains { E2EViewFrames.visibleFrame($0, in: w) != nil }
          let start = Date()
          E2EInput.scroll(dy: back ? page.height * 0.25 : -page.height * 0.8, at: NSPoint(x: page.midX, y: page.midY), in: w)
          await ctx.sleep(0.05)  // Measured: a wheel step's pace, its stall counted in `slowest`
          slowest = max(slowest, Date().timeIntervalSince(start))
        }
        return (E2EViewFrames.visibleFrame(id, in: w) != nil, slowest)
      }
      // One of them: the two longest (Android NDK's and ScreenAI's) go through the same chunked rows.
      for name in ["ScreenAI Library"] {
        try await ctx.step("\(name)'s license opens at once and scrolls through without a stall") {
          let entry = try ctx.unwrap(chromium.first { $0.name == name }, "\(name)'s entry")
          let size = data.texts(of: entry).map(\.utf16.count).reduce(0, +)
          let pieces = data.chunks(of: entry).count
          ctx.log("\(name): \(size) characters, \(pieces) pieces")
          ctx.expect(size > 400_000, "\(name): one of the longest", "\(size)")
          // From the top: past Convex's crates and into Chromium's section.
          do {
            let first = try ctx.unwrap(chromium.first, "Chromium's first")
            let reached = await scrollDown(to: "acknowledgements.row.\(first.id)", later: chromium.dropFirst(), steps: 200)
            ctx.expect(reached.reached, "Chromium's section reached, after Convex's crates")
            try await self.windowAtRest(ctx, "the page settled", in: w)
            ctx.capture(w, "acknowledgements-chromium")
          }
          let later = chromium.drop { $0.id != entry.id }.dropFirst()
          let found = await scrollDown(to: "acknowledgements.row.\(entry.id)", later: later, steps: 200)
          ctx.expect(found.reached, "\(name)'s row reached")
          let row = try await ctx.visibleControl("acknowledgements.row.\(entry.id)", in: w, "\(name)'s row")
          let clicked = Date()
          await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
          try await ctx.waitUntil("\(name): its license's first piece", timeout: 5) {
            E2EViewFrames.frame("acknowledgements.piece.\(entry.id).0", in: w) != nil
          }
          let opened = Date().timeIntervalSince(clicked)
          ctx.log("\(name): open in \(Int(opened * 1000)) ms")
          ctx.expect(opened < 2, "\(name): open in under 2 s", "\(Int(opened * 1000)) ms")
          try await self.windowAtRest(ctx, "the license settled", in: w)
          ctx.capture(w, "acknowledgements-long-\(name == "ScreenAI Library" ? "screenai" : "ndk")")
          let through = await scrollDown(to: "acknowledgements.piece.\(entry.id).\(pieces - 1)", later: later, steps: 600)
          ctx.log("\(name): slowest wheel step \(Int(through.slowest * 1000)) ms")
          ctx.expect(through.reached, "\(name): scrolled to its license's last piece")
          ctx.expect(through.slowest < 1, "\(name): no wheel step stalls", "\(Int(through.slowest * 1000)) ms")
        }
      }

      try await ctx.step("the command bar's Acknowledgements goes to the open page, not a second one") {
        system.env.run(.openAcknowledgements)
        _ = await ctx.poll(timeout: 0.3) { system.env.context.tabs.filter { DewPage.page($0.url) == .acknowledgements }.count != 1 }
        ctx.expectEqual(system.env.context.tabs.filter { DewPage.page($0.url) == .acknowledgements }.count, 1, "one page")
        ctx.expect(app.currentWorkspace?.primaryTab?.dewPage == .acknowledgements, "in front")
      }
    }

    // Every Chromium page fails like a page that doesn't exist (`DewBlockedPages.h`): Chromium's URL blocklist is
    // `chrome://*` and `chrome-untrusted://*`, its allow-list extensions and print preview. A page that works in Chrome,
    // one that's blank or refused in Dew, Chromium's notices (Dew's own are dew://acknowledgements), a made-up one:
    // Dew's card, a history entry. What opens
    // Dew's stand-in (print preview's page as a page, chrome-untrusted://, devtools://, Chromium's commands) fails the
    // same way and keeps the address it was given.
    s.test("dew pages: every Chromium page but extensions and print preview fails with Dew's card, commands too",
           timeout: 240, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Every Chromium page", tree: [("page", [])])
      let id = tree["page"]
      try await ctx.clickRow(d, w, id)
      let b = try await ctx.readyBrowser(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
      let code = Int(DewBlockedPageNetError)
      ctx.expectEqual(DewEngineURLBlocklist(), ["chrome://*", "chrome-untrusted://*"], "the blocklist is every Chromium page")

      @MainActor func typed(_ address: String) throws -> URL {
        try ctx.unwrap(SearchNavigation.url(for: address, engine: .google, forceSearch: false), "address for \(address)")
      }
      @MainActor func fails(_ what: String, _ url: URL, host: String? = nil) async throws {
        try await ctx.waitUntil("\(what): Dew's card", timeout: 8) {
          b.state.lastError?.code == code && !b.state.isLoading && tab.liveState.loadState.error?.code == code
            && (host.map { b.state.lastError?.failedURL?.host == $0 } ?? (b.state.lastError?.failedURL == url))
        }
        if host == nil {
          ctx.expect(b.state.url == url, "\(what): the page keeps the address it was given", "\(b.state.url?.absoluteString ?? "nil")")
          ctx.expect(tab.url == url, "\(what): and the top bar shows it", "\(tab.url?.absoluteString ?? "nil")")
          ctx.expect(!(b.state.title ?? "").contains("dew-blocked"), "\(what): titled with it", b.state.title ?? "nil")
        }
        ctx.expect(!b.state.isCrashed, "\(what): the page didn't crash")
        let doc = try await ctx.js(b, "location.href")
        ctx.expect(doc == .string("chrome-error://chromewebdata/"), "\(what): Chromium's error page, not the page", "\(doc)")
      }
      @MainActor func opens(_ what: String, _ url: URL, host: String) async throws {
        let page = try await ctx.waitForJS(b, "location.protocol === 'chrome:' && location.host === '\(host)' && document.readyState === 'complete'", timeout: 10)
        ctx.expect(page == .bool(true), "\(what): Chromium's page", "\(page)")
        ctx.expect(b.state.lastError == nil && tab.liveState.loadState.error == nil, "\(what): no error",
                   "\(b.state.lastError.map { "\($0.code)" } ?? "none")")
      }

      // Pages that work in Chrome, pages that were blank or refused in Dew, CEF 156's newest, one that doesn't exist.
      for address in ["chrome://settings", "chrome://settings/passwords", "chrome://version", "chrome://flags", "chrome://history",
                      "chrome://downloads", "chrome://password-manager", "chrome://gpu", "chrome://net-internals", "chrome://terms",
                      "chrome://new-tab-page", "chrome://newtab", "chrome://webui-gallery", "chrome://critical-actions-internals",
                      "chrome://credits", "chrome://license", "chrome://dew-e2e-no-such-page", "chrome:settings", "about:version",
                      "about:credits", "about:newtab"] {
        let url = try typed(address)
        app.runtime.navigate(tab, to: url)
        let host = address.hasPrefix("about:") ? String(address.dropFirst(6)) : (address.hasPrefix("chrome:settings") ? "settings" : URL(string: address)?.host ?? "")
        try await fails("typed \(address)", url, host: host == "newtab" ? "new-tab-page" : host)  // Chromium's own rewrite
      }

      // The page Dew keeps: extension management (dew://extensions).
      for (address, host) in [("chrome://extensions/shortcuts", "extensions")] {
        let url = try typed(address)
        app.runtime.navigate(tab, to: url)
        try await opens("typed \(address)", url, host: host)
      }

      // Print preview's pages opened as a page, and DevTools' front end: Dew's stand-in.
      for address in ["chrome://print", "chrome-untrusted://print", "devtools://devtools/bundled/devtools_app.html"] {
        let url = try typed(address)
        app.runtime.navigate(tab, to: url)
        try await fails("typed \(address)", url)
        if address.hasPrefix("devtools:") {
          try await self.windowAtRest(ctx, "the card settled", in: w)
          ctx.capture(w, "blocked page card devtools")
        }
      }

      // A stand-in typed for a page that opens itself here (only a private page can't have it) stays what was typed.
      let typedStandIn = try ctx.unwrap(URL(string: "chrome://dew-blocked/?chrome%3A%2F%2Fextensions"), "stand-in address")
      app.runtime.navigate(tab, to: typedStandIn)
      try await ctx.waitUntil("a typed stand-in: Dew's card at its own address", timeout: 8) {
        b.state.lastError?.code == code && !b.state.isLoading && b.state.url == typedStandIn && tab.url == typedStandIn
      }

      // Chromium's commands, from a web page: Dew's card and a history entry, where Chromium alone would refuse them
      // silently and leave the command's address over the page before. Those that crash or hang only the page's renderer
      // or say memory is low; the browser's own are last, in their own test.
      let start = try ctx.fixture("/tab", ["n": "commands"])
      for address in ["chrome://kill", "chrome://crash", "chrome://hang", "chrome://shorthang", "chrome://crash/rust", "chrome://gpucrash",
                      "chrome://memory-pressure-moderate", "CHROME://KILL/?x=1", "about:crash", "view-source:chrome://kill",
                      "about://kill", "about:/crash", "view-source:about://kill"] {
        app.runtime.navigate(tab, to: start)
        try await ctx.waitUntil("the web page before \(address)", timeout: 8) { b.state.url == start && !b.state.isLoading && b.state.lastError == nil }
        let url = try typed(address)
        app.runtime.navigate(tab, to: url)
        try await fails("typed \(address)", url)
        ctx.expect(app.runtime.canGoBack(tab), "typed \(address): Back is on")
        if address == "chrome://kill" {
          try await self.windowAtRest(ctx, "the card settled", in: w)
          ctx.capture(w, "blocked page card command")
          app.runtime.goBack(tab)
          try await ctx.waitUntil("Back: the web page", timeout: 8) { b.state.url == start && b.state.lastError == nil && !b.state.isLoading }
          app.runtime.goForward(tab)
          try await fails("Forward to chrome://kill", url)
        }
      }
      // Left on the card for a typed New Tab page, freed while hidden and shown again: Dew loads the entry the page is on
      // again, which still fails as a refused page rather than opening a blank one.
      let newTab = try typed("chrome://newtab")
      app.runtime.navigate(tab, to: newTab)
      try await fails("typed chrome://newtab, before it's freed", newTab, host: "new-tab-page")
      b.setVisible(false)
      try ctx.require(b.discard(), "the page on the card is freed while hidden")
      b.setVisible(true)
      try await ctx.waitUntil("shown again: it loads again", timeout: 8) { !b.state.isDiscarded }
      try await fails("typed chrome://newtab, shown again after it was freed", newTab, host: "new-tab-page")
      _ = await ctx.poll(timeout: 0.5) { b.state.url?.absoluteString == "about:blank" || b.state.lastError?.code != code }
      ctx.expect(b.state.url?.absoluteString != "about:blank" && b.state.lastError?.code == code,
                 "shown again after it was freed: still the card, not a blank page", "\(b.state.url?.absoluteString ?? "nil")")

      let after = try ctx.fixture("/tab", ["n": "after"])
      app.runtime.navigate(tab, to: after)
      try await ctx.waitUntil("a web page again", timeout: 8) { b.state.url == after && b.state.lastError == nil && !b.state.isLoading }
    }

    // An extension's chrome.tabs.create: Chrome makes the tab, Dew adopts it. A blocked page gets the card with no API
    // error (password managers link to chrome://settings/passwords); print preview's page as a page opens Dew's stand-in;
    // Chrome's own blank tab (tabs.create({})) is about:blank, the same tab to the extension.
    s.test("dew pages: an extension's tab on a Chromium page shows Dew's card, its blank tab is about:blank and keeps its id",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Extension tabs on Chromium pages", tree: [("page", [])])
      let id = tree["page"]
      try await ctx.clickRow(d, w, id)
      let b = try await ctx.readyBrowser(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
      let code = Int(DewBlockedPageNetError)
      let before = Set(app.library.workspaces.flatMap(\.tabs).map(\.id))
      ctx.onCleanup { for t in app.library.workspaces.flatMap(\.tabs) where !before.contains(t.id) { app.actions.removeTab(t, canUndo: false) } }
      @MainActor func newTabs() -> [BrowserTab] { app.library.workspaces.flatMap(\.tabs).filter { !before.contains($0.id) } }

      _ = try await ctx.probeExtension()
      let c = try ctx.fixture("/tab", ["n": "extension"])
      app.runtime.navigate(tab, to: c)
      try await ctx.waitUntil("the extension's page", timeout: 8) { b.state.url == c && !b.state.isLoading }
      _ = try await ctx.waitForJS(b, "document.documentElement.getAttribute('data-dewprobe') === 'cs-ran'", timeout: 15)

      /// tabs.create({url}) ('' for none): the extension's answer and the page Dew made of the tab.
      @MainActor func create(_ url: String) async throws -> (answer: JSONValue, tab: BrowserTab, browser: any BrowserHandle) {
        await d.e2eSelectTab(id: id)
        let opened = Set(newTabs().map(\.id))
        _ = try await ctx.js(b, "document.documentElement.removeAttribute('data-dewprobe-opentab'), " +
                                "(window.postMessage({type: 'dewprobe-request', what: 'open-tab', url: \(ctx.jsString(url))}, '*'), true)")
        let answer = try await ctx.waitForJS(b, "document.documentElement.getAttribute('data-dewprobe-opentab')", timeout: 10)
        try await ctx.waitUntil("tabs.create '\(url)': a new page", timeout: 15) { newTabs().contains { !opened.contains($0.id) } }
        let t = try ctx.unwrap(newTabs().first { !opened.contains($0.id) }, "the extension's tab")
        try await ctx.waitUntil("its browser", timeout: 10) { d.e2eBrowser(tabID: t.id.uuidString) != nil }
        return (JSONValue.parse(answer.string ?? ""), t, try ctx.unwrap(d.e2eBrowser(tabID: t.id.uuidString), "its browser"))
      }

      for (url, host) in [("chrome://settings/passwords", "settings"), ("chrome://print", "print")] {
        let made = try await create(url)
        ctx.expect(made.answer["tabId"].int != nil && made.answer["error"].string == nil, "tabs.create '\(url)': a tab, no error", "\(made.answer)")
        try await ctx.waitUntil("tabs.create '\(url)': Dew's card", timeout: 10) {
          made.browser.state.lastError?.code == code && made.browser.state.lastError?.failedURL?.host == host && !made.browser.state.isLoading
            && made.tab.liveState.loadState.error?.code == code
        }
        ctx.expect(made.browser.state.url?.scheme == "chrome" && made.browser.state.url?.host == host,
                   "tabs.create '\(url)': the page shows the address it opened", "\(made.browser.state.url?.absoluteString ?? "nil")")
        let doc = try await ctx.js(made.browser, "location.href")
        ctx.expect(doc == .string("chrome-error://chromewebdata/"), "tabs.create '\(url)': Chromium's error page, not the page", "\(doc)")
      }

      let blank = try await create("")
      let tabID = try ctx.unwrap(blank.answer["tabId"].int, "tabs.create({}): a tab (\(blank.answer))")
      try await ctx.waitUntil("tabs.create({}): about:blank", timeout: 10) {
        blank.browser.state.url?.absoluteString == "about:blank" && blank.browser.state.lastError == nil && !blank.browser.state.isLoading
      }
      ctx.expect(blank.tab.liveState.loadState.error == nil, "tabs.create({}): no card")
      ctx.expect(!app.runtime.canGoBack(blank.tab), "tabs.create({}): Back is off (Chrome's New Tab page never opened)")
      await d.e2eSelectTab(id: blank.tab.id.uuidString)
      try await self.windowAtRest(ctx, "the blank tab settled", in: w)
      ctx.capture(w, "extension blank tab")
      await d.e2eSelectTab(id: id)
      _ = try await ctx.js(b, "document.documentElement.removeAttribute('data-dewprobe-taburl'), " +
                              "(window.postMessage({type: 'dewprobe-request', what: 'tab-url', tabId: \(tabID)}, '*'), true)")
      let asked = try await ctx.waitForJS(b, "document.documentElement.getAttribute('data-dewprobe-taburl')", timeout: 10)
      let known = JSONValue.parse(asked.string ?? "")
      ctx.expect(known["tabId"].int == tabID && known["url"].string == "about:blank",
                 "tabs.get(\(tabID)): the extension's tab is that page, at about:blank", "\(known)")

      // tabs.update of that tab to DevTools' front end: Chromium 156 refuses it to every extension, the debugger
      // permission or not (`OnBeforeBrowse` would give it Dew's card if one ever got through); the tab stays blank.
      let devtools = "devtools://devtools/bundled/devtools_app.html"
      _ = try await ctx.js(b, "document.documentElement.removeAttribute('data-dewprobe-updatetab'), " +
                              "(window.postMessage({type: 'dewprobe-request', what: 'update-tab', tabId: \(tabID), url: \(ctx.jsString(devtools))}, '*'), true)")
      let updated = JSONValue.parse(try await ctx.waitForJS(b, "document.documentElement.getAttribute('data-dewprobe-updatetab')", timeout: 10).string ?? "")
      ctx.expect(updated["error"].string?.contains("devtools://") == true, "tabs.update '\(devtools)': Chromium refuses it", "\(updated)")
      _ = await ctx.poll(timeout: 0.5) { blank.browser.state.url?.absoluteString != "about:blank" || blank.browser.state.lastError != nil }
      ctx.expect(blank.browser.state.url?.absoluteString == "about:blank" && blank.browser.state.lastError == nil,
                 "tabs.update '\(devtools)': the tab stays blank", "\(blank.browser.state.url?.absoluteString ?? "nil")")

      // Chrome's New Tab page in place of an extension's tab on a website (tabs.update): Dew's blank page, as
      // tabs.create({}), never a refused Chromium page. Typed, chrome://newtab still fails (above).
      let site = try ctx.fixture("/tab", ["n": "extension-site"])
      let onSite = try await create(site.absoluteString)
      let onSiteID = try ctx.unwrap(onSite.answer["tabId"].int, "tabs.create '\(site)': a tab (\(onSite.answer))")
      try await ctx.waitUntil("tabs.create '\(site)': the website", timeout: 10) { onSite.browser.state.url == site && !onSite.browser.state.isLoading }
      _ = try await ctx.js(b, "document.documentElement.removeAttribute('data-dewprobe-updatetab'), " +
                              "(window.postMessage({type: 'dewprobe-request', what: 'update-tab', tabId: \(onSiteID), url: 'chrome://newtab'}, '*'), true)")
      let toNewTab = JSONValue.parse(try await ctx.waitForJS(b, "document.documentElement.getAttribute('data-dewprobe-updatetab')", timeout: 10).string ?? "")
      ctx.expect(toNewTab["error"].string == nil, "tabs.update 'chrome://newtab': no error", "\(toNewTab)")
      try await ctx.waitUntil("tabs.update 'chrome://newtab': about:blank, not a refused page", timeout: 10) {
        onSite.browser.state.url?.absoluteString == "about:blank" && onSite.browser.state.lastError == nil && !onSite.browser.state.isLoading
      }
      ctx.expect(onSite.tab.liveState.loadState.error == nil, "tabs.update 'chrome://newtab': no card")

      // An extension reloading with one of its own pages open (runtime.reload; a password manager does after a permission
      // grant): Chrome sends that page's tab, the only one of its window, to the New Tab page as it unloads. Dew closes it.
      let ownPages = try await Self.ownPagesExtension(ctx)
      app.runtime.navigate(onSite.tab, to: ownPages.page)
      try await ctx.waitUntil("the extension's own page", timeout: 10) { onSite.browser.state.url == ownPages.page && !onSite.browser.state.isLoading }
      _ = try? await ctx.js(onSite.browser, "(setTimeout(() => chrome.runtime.reload(), 0), true)")
      let closed = await ctx.poll(timeout: 10) { app.library.tab(withID: onSite.tab.id) == nil }
      ctx.expect(closed, "runtime.reload: its page closed", "title \(onSite.tab.title) document \(onSite.browser.state.url?.absoluteString ?? "nil")")
    }

    // Each way an extension with its own page open goes. An ordinary page closes and the next one shows; a pinned page
    // and a favorite are freed in place and load again when opened. Extensions are per profile: a switch to a workspace
    // on another profile turns none off and leaves the page loaded, and turned off in another profile, only that
    // profile's page of it closes.
    s.test("dew pages: an extension's own pages close as it goes, stay freed when pinned or a favorite, and stay loaded through workspace switches and its turning off in another profile",
           timeout: 240, requires: [.shellDriver, .fixtures, .realEngine, .commandDriver]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(E2ECommandDriver.system?.extensions, "extensions system")
      let (saved, savedStates) = (system.model.settings, system.model.profileStates)
      ctx.onCleanup {
        system.model.replaceSettings(saved, states: savedStates)
        await system.model.syncChromeEnabledState()
      }

      let look = app.colorScheme
      ctx.onCleanup { app.colorScheme = look }
      app.colorScheme = .light

      // The extension's page `row`, on screen.
      @MainActor func open(_ row: String, _ own: URL) async throws -> BrowserTab {
        let tab = try ctx.unwrap(UUID(uuidString: row).flatMap(app.library.tab(withID:)), "tab")
        try await ctx.clickRow(d, w, row)
        let b = try await ctx.readyBrowser(d, w, row)
        app.runtime.navigate(tab, to: own)
        try await ctx.waitUntil("the extension's own page", timeout: 15) { b.state.url == own && !b.state.isLoading && tab.title == "Own page" }
        return tab
      }
      @MainActor func state(_ tab: BrowserTab) -> String {
        "listed \(app.library.tab(withID: tab.id) != nil) loaded \(tab.liveState.hasBrowser) title '\(tab.title)' " +
          "document \(app.runtime.browser(for: tab)?.state.documentURL?.scheme ?? "none")"
      }
      @MainActor func freed(_ tab: BrowserTab, _ own: URL) -> Bool {
        app.library.tab(withID: tab.id) != nil && !tab.liveState.hasBrowser && tab.title == "Own page" && tab.url == own
      }
      @MainActor func loaded(_ what: String, _ tab: BrowserTab, _ own: URL) async {
        let shown = await ctx.poll(timeout: 15) {
          guard let b = app.runtime.browser(for: tab) else { return false }
          return b.state.documentURL == own && !b.state.isLoading && b.state.lastError == nil && b.view.window === w
        }
        let text = shown ? (try? await ctx.js(app.runtime.browser(for: tab)!, "document.body.innerText"))?.string : nil
        ctx.expect(text?.contains("Extension page") == true, what, state(tab))
      }
      @MainActor func reload(_ tab: BrowserTab, reopening: Bool = false) async throws {
        let b = try ctx.unwrap(app.runtime.browser(for: tab), "its browser")
        _ = try? await ctx.js(b, reopening ? "(chrome.storage.local.set({reopen: true}).then(() => chrome.runtime.reload()), true)"
                                           : "(setTimeout(() => chrome.runtime.reload(), 0), true)")
      }

      for way in ["reloads", "reloads and opens its page again", "is turned off", "is removed"] {
        let ext = try await Self.ownPagesExtension(ctx)
        let tree = try await ctx.workspace(d, "Own", tree: [("before", []), ("page", []), ("after", [])])
        let tab = try await open(tree["page"], ext.page)
        switch way {
        case "is turned off":
          // Off in Dew, everywhere (as its menu does), so Dew's states agree and no later sync turns it back on.
          system.model.setOnEverywhere(ext.id, false)
          await system.model.syncChromeEnabledState()
        case "is removed": try await system.model.uninstall(ext.id)
        default: try await reload(tab, reopening: way != "reloads")
        }
        _ = await ctx.poll(timeout: 8) { app.library.tab(withID: tab.id) == nil }
        await ctx.sleep(1.5)
        if way == "reloads" { ctx.capture(w, "extension-page-ordinary") }
        ctx.expect(app.library.tab(withID: tab.id) == nil, "ordinary, its extension \(way): closed", state(tab))
        let copies = app.library.workspaces.flatMap(\.tabs).filter { $0.url?.host() == ext.id }
        if way == "reloads and opens its page again" {
          ctx.expect(copies.count == 1 && copies.first?.title == "Own page", "one copy of it", copies.map(state).joined(separator: ", "))
          for copy in copies { app.actions.removeTab(copy, canUndo: false) }
        } else {
          ctx.expect(copies.isEmpty && ctx.isDisplayed(d, w, tree["after"]), "\(way): the next page shows", copies.map(state).joined(separator: ", "))
        }
      }

      // Freed on screen, a pinned page or a favorite leaves the pane empty: a hidden sidebar comes in then.
      let layout = app.layout
      let sidebar = (shown: layout.showLeftPanel, floating: layout.leftPanelFloatingEnabled)
      @MainActor func sidebarBack() { app.setLeftPanel(showing: sidebar.shown, floating: sidebar.floating) }
      ctx.onCleanup { sidebarBack() }
      @MainActor func hideSidebar() async throws {
        app.setLeftPanel(showing: false, floating: true)
        try await ctx.waitUntil("the sidebar hidden", timeout: 3) { !layout.showLeftPanel }
      }

      let ext = try await Self.ownPagesExtension(ctx)
      let tree = try await ctx.workspace(d, "Own pinned", tree: [("page", []), ("other", [])])
      let pinned = try await open(tree["page"], ext.page)
      app.actions.togglePin(pinned, notify: false)
      try await hideSidebar()
      try await reload(pinned)
      _ = await ctx.poll(timeout: 8) { freed(pinned, ext.page) }
      await ctx.sleep(1.5)
      ctx.capture(w, "extension-page-pinned")
      ctx.expect(freed(pinned, ext.page) && pinned.pinned, "pinned: freed, with its name and address", state(pinned))
      ctx.expect(app.showsNoPage && layout.showLeftPanel, "pinned: the pane is empty, and the hidden sidebar came in")
      sidebarBack()
      try await ctx.clickRow(d, w, tree["page"])
      await loaded("pinned: a click loads it", pinned, ext.page)
      app.actions.togglePin(pinned, notify: false)

      try ctx.require(app.actions.favoritePlacesLeft >= 1, "a free favorite place")
      let favorites = try await ctx.workspace(d, "Own favorite", tree: [("page", []), ("other", [])])
      let favorite = try await open(favorites["page"], ext.page)
      ctx.expect(app.actions.makeFavorite(favorite), "a favorite")
      ctx.onCleanup { if favorite.isFavorite { app.actions.unfavorite(favorite) } }
      await ctx.sleep(1)
      try await hideSidebar()
      try await reload(favorite)
      _ = await ctx.poll(timeout: 8) { freed(favorite, ext.page) }
      await ctx.sleep(1.5)
      ctx.capture(w, "extension-page-favorite")
      ctx.expect(favorite.isFavorite && freed(favorite, ext.page), "favorite: freed, with its name and address", state(favorite))
      ctx.expect(app.showsNoPage && layout.showLeftPanel, "favorite: the pane is empty, and the hidden sidebar came in")
      sidebarBack()
      @MainActor func clickFavorite() async throws {
        let place = try ctx.unwrap(app.library.favorites(for: app.currentWorkspace).firstIndex(of: favorite), "its place")
        let tile = try ctx.unwrap(E2EViewFrames.frame("applets.tile.\(place)", in: w), "its tile")
        await E2EInput.click(at: NSPoint(x: tile.midX, y: tile.midY), in: w)
      }
      try await clickFavorite()
      await loaded("favorite: a click loads it", favorite, ext.page)

      let work = app.actions.createProfile(name: "E2E Own Work \(Int.random(in: 1000...9999))")
      ctx.onCleanup { app.actions.deleteProfile(work.id) }
      let away = try await ctx.workspace(d, "Own away", tree: [("o", []), ("page", [])])
      let awayWS = try ctx.unwrap(UUID(uuidString: away.ws).flatMap { app.library.workspace(withID: $0) }, "away")
      app.actions.setProfile(work.id, for: awayWS)
      system.model.setOn(ext.id, true, inProfiles: [BrowserProfile.personalID, work.id])
      let home = try await ctx.workspace(d, "Own home", tree: [("page", []), ("other", [])])
      let page = try await open(home["page"], ext.page)
      @MainActor func isOn() -> Bool { ctx.engine.extensions.installed.first { $0.id == ext.id }?.isEnabled == true }
      @MainActor func stays(_ what: String) -> Bool {
        let fine = app.library.tab(withID: page.id) != nil && page.liveState.hasBrowser && isOn()
        ctx.expect(fine, what, state(page))
        return fine
      }
      _ = stays("on in Personal: the page stays")
      await d.e2eSelectWorkspace(id: away.ws)
      await ctx.sleep(1.5)
      _ = stays("a switch to a workspace on another profile: still on, the page still loaded")
      await d.e2eSelectWorkspace(id: home.ws)
      await loaded("back: shown as it was", page, ext.page)
      // Quick switches: there and back at once, or a moment later.
      for wait in [0, 0.01, 0.03, 0.1] {
        await d.e2eSelectWorkspace(id: away.ws)
        if wait > 0 { await ctx.sleep(wait) }
        await d.e2eSelectWorkspace(id: home.ws)
        await ctx.sleep(1.5)
        _ = stays("there and back after \(wait) s: the page is still loaded")
        await loaded("there and back after \(wait) s: shown", page, ext.page)
      }

      // Its page in the other profile, then the extension turned off there alone: that page closes, Personal's stays.
      await d.e2eSelectWorkspace(id: away.ws)
      try await ctx.waitUntil("its copy on in the other profile", timeout: 30) {
        await DewEngineBootstrap.isolatedProfileExtensions(app.engine, profileID: work.id.uuidString)?.first { $0.id == ext.id }?.isEnabled == true
      }
      let workPage = try await open(away["page"], ext.page)
      ctx.expect(app.runtime.browser(for: workPage)?.profile == work.engineProfile, "the other profile's page runs in it", state(workPage))
      system.model.setOn(ext.id, false, inProfiles: [work.id])
      ctx.expect(await ctx.poll(timeout: 10) { app.library.tab(withID: workPage.id) == nil },
                 "turned off in the other profile: its page there closes", state(workPage))
      await ctx.sleep(1.5)
      _ = stays("turned off in the other profile: Personal's page stays loaded")
      ctx.capture(w, "extension-page-other-profile-off")
      await d.e2eSelectWorkspace(id: home.ws)
      await loaded("back in Personal: shown as it was", page, ext.page)
    }

    // Chromium names an extension's page "New Tab" as the extension goes, and gives its own name back a moment later. The
    // page is freed or closed under its own name however late that comes: held back here, it never does.
    s.test("dew pages: an extension's own page keeps its name as the extension goes, with a title or without one",
           timeout: 180, requires: [.shellDriver, .fixtures, .realEngine, .commandDriver]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(E2ECommandDriver.system?.extensions, "extensions system")
      let look = app.colorScheme
      app.colorScheme = .light
      ctx.onCleanup {
        DewEngineBootstrap.setHoldsNewTabNameForTesting(false)
        app.colorScheme = look
      }
      try ctx.require(app.actions.favoritePlacesLeft >= 1, "a free favorite place")

      for (place, way, titled) in [
        ("pinned", "reloads", true), ("pinned", "reloads", false), ("pinned", "is turned off", true), ("pinned", "is removed", true),
        ("favorite", "reloads", true), ("favorite", "is turned off", false), ("ordinary", "reloads", true), ("ordinary", "is removed", false),
      ] {
        let what = "\(place), \(titled ? "titled" : "untitled"), its extension \(way)"
        let ext = try await Self.ownPagesExtension(ctx)
        let own = titled ? ext.page : ext.page.deletingLastPathComponent().appendingPathComponent("untitled.html")
        let tree = try await ctx.workspace(d, "Own name", tree: [("page", []), ("other", [])])
        let tab = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap(app.library.tab(withID:)), "tab")
        try await ctx.clickRow(d, w, tree["page"])
        let b = try await ctx.readyBrowser(d, w, tree["page"])
        app.runtime.navigate(tab, to: own)
        let name = titled ? "Own page" : own.absoluteString
        try await ctx.waitUntil("\(what): its page, named \(name)", timeout: 15) {
          b.state.documentURL == own && !b.state.isLoading && tab.titleForTabRow == name
        }
        if place == "pinned" { app.actions.togglePin(tab, notify: false) }
        if place == "favorite" { ctx.expect(app.actions.makeFavorite(tab), "\(what): a favorite") }

        DewEngineBootstrap.setHoldsNewTabNameForTesting(true)
        switch way {
        case "is turned off": try await ctx.engine.extensions.setEnabled(ext.id, enabled: false)
        case "is removed": try await system.model.uninstall(ext.id)
        default: _ = try? await ctx.js(b, "(setTimeout(() => chrome.runtime.reload(), 0), true)")
        }
        let gone = await ctx.poll(timeout: 8) { !tab.liveState.hasBrowser }
        DewEngineBootstrap.setHoldsNewTabNameForTesting(false)
        ctx.expect(gone && (app.library.tab(withID: tab.id) == nil) == (place == "ordinary"), "\(what): \(place == "ordinary" ? "closed" : "freed")")
        ctx.expect(tab.titleForTabRow == name && tab.url == own, "\(what): its name and address stay", "'\(tab.titleForTabRow)'")
        if way == "reloads", place != "ordinary" {
          await ctx.sleep(1)  // the row's own animation, for the capture
          ctx.capture(w, "extension-page-name-\(place)-\(titled ? "titled" : "untitled")")
        }
        if tab.isFavorite { app.actions.unfavorite(tab) }
        if tab.pinned { app.actions.togglePin(tab, notify: false) }
      }
    }

    // The rest of what an extension shows, as it goes: its popup and its side panel close, as in Chrome. A page of its own
    // closes too when it was freed in place, and when another extension has the New Tab page (Chromium sends the page
    // to that extension's instead).
    s.test("dew pages: an extension's own popup and side panel close as it reloads, and so does a page freed in place or with another extension's New Tab page",
           timeout: 150, requires: [.shellDriver, .fixtures, .realEngine, .commandDriver]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(E2ECommandDriver.system?.extensions, "extensions system")
      let (saved, savedStates, look) = (system.model.settings, system.model.profileStates, app.colorScheme)
      ctx.onCleanup {
        system.closePopup()
        system.sidePanels.closeShown()
        app.colorScheme = look
        system.model.replaceSettings(saved, states: savedStates)
        await system.model.syncChromeEnabledState()
      }
      app.colorScheme = .light
      let tree = try await ctx.workspace(d, "Own views", tree: [("page", []), ("other", [])])
      try await ctx.clickRow(d, w, tree["other"])
      _ = try await ctx.readyBrowser(d, w, tree["other"])
      @MainActor func everywhere(_ id: String) async {
        system.model.setOnEverywhere(id, true)
        await system.model.syncChromeEnabledState()
        system.model.dismissNewExtension()
      }

      for what in ["popup", "side panel"] {
        let panel = what == "side panel"
        let ext = try await Self.ownPagesExtension(ctx, adding: panel
          ? ["action": [:], "side_panel": ["default_path": "page.html"], "permissions": ["storage", "sidePanel"]]
          : ["action": ["default_popup": "page.html"]])
        await everywhere(ext.id)
        if panel {
          guard system.controller.supportsSidePanels else { try ctx.envBlocked("an engine without side panels") }
          let tab = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap(app.library.tab(withID:)), "tab")
          try await ctx.clickRow(d, w, tree["page"])
          let b = try await ctx.readyBrowser(d, w, tree["page"])
          app.runtime.navigate(tab, to: ext.page)
          try await ctx.waitForJS(b, "!!(window.chrome && chrome.sidePanel)")
          _ = try await ctx.js(b, "chrome.sidePanel.setPanelBehavior({openPanelOnActionClick: true}).then(() => true)")
          app.runtime.navigate(tab, to: try ctx.fixture("/tab", ["n": "own-views"]))
          try await ctx.waitUntil("a website again", timeout: 10) { b.state.url?.scheme == "http" && !b.state.isLoading }
        }
        @MainActor func shown() -> (any BrowserHandle)? {
          panel ? system.sidePanels.shownSession(ext.id)?.handle : system.popup?.handle
        }
        system.togglePopup(ext.id)
        try await ctx.waitUntil("its \(what)", timeout: 15) { shown()?.state.isLoading == false && shown()?.state.documentURL == ext.page }
        let view = try ctx.unwrap(shown(), "its \(what)")
        try await ctx.waitForJS(view, "document.body.innerText.includes('Extension page')")
        await ctx.sleep(0.5)
        ctx.capture(w, "extension-\(what.replacingOccurrences(of: " ", with: "-"))-open")
        _ = try? await ctx.js(view, "(setTimeout(() => chrome.runtime.reload(), 0), true)")
        let closed = await ctx.poll(timeout: 8) { shown() == nil }
        await ctx.sleep(1.5)
        ctx.capture(w, "extension-\(what.replacingOccurrences(of: " ", with: "-"))-reloaded")
        ctx.expect(closed && shown() == nil, "its \(what), as it reloads: closed",
                   "document \(shown()?.state.documentURL?.absoluteString ?? "none")")
        system.closePopup()
        system.sidePanels.closeShown()
      }

      // An extension's own page, in `row` (the row above may have just closed).
      @MainActor func open(_ row: String, _ own: URL) async throws -> BrowserTab {
        let tab = try ctx.unwrap(UUID(uuidString: row).flatMap(app.library.tab(withID:)), "tab")
        try await ctx.clickSettledRow(d, w, row)
        let b = try await ctx.readyBrowser(d, w, row)
        app.runtime.navigate(tab, to: own)
        try await ctx.waitUntil("the extension's own page", timeout: 15) { b.state.url == own && !b.state.isLoading && tab.title == "Own page" }
        return tab
      }
      @MainActor func closes(_ tab: BrowserTab, _ what: String) async {
        let closed = await ctx.poll(timeout: 8) { app.library.tab(withID: tab.id) == nil }
        ctx.expect(closed, "\(what): closed", "title \(tab.title ?? "-") freed \(tab.liveState.isDiscarded) document " +
          "\(app.runtime.browser(for: tab)?.state.documentURL?.absoluteString ?? "none")")
      }
      let freed = try await Self.ownPagesExtension(ctx)
      let rows = try await ctx.workspace(d, "Own freed", tree: [("page", []), ("own", []), ("taken", []), ("refused", []), ("other", [])])
      let page = try await open(rows["page"], freed.page)
      try await ctx.clickRow(d, w, rows["other"])
      _ = try await ctx.readyBrowser(d, w, rows["other"])
      let discarded = await ctx.poll(timeout: 8, interval: 0.3) { app.runtime.discard(page) }
      try ctx.require(discarded, "freed in place")
      // Off in Dew, everywhere, so the installs below don't sync it back on.
      system.model.setOnEverywhere(freed.id, false)
      await system.model.syncChromeEnabledState()
      await closes(page, "freed in place, its extension turned off")

      let newTabs = try await Self.ownPagesExtension(ctx, adding: ["name": "Dew E2E New Tab", "chrome_url_overrides": ["newtab": "page.html"]])
      let ext = try await Self.ownPagesExtension(ctx)
      // Its page went on to one of an extension that's off, which can't load: Reload there isn't this extension going.
      let refused = try await open(rows["refused"], ext.page)
      let stays = try ctx.unwrap(app.runtime.browser(for: refused), "its browser")
      app.runtime.navigate(refused, to: freed.page)
      try await ctx.waitUntil("the page can't load", timeout: 10) { stays.state.lastError != nil && !stays.state.isLoading }
      app.runtime.reload(refused)
      let gone = await ctx.poll(timeout: 3) { app.library.tab(withID: refused.id) == nil || stays.state.url != freed.page }
      ctx.expect(!gone, "Reload on another extension's page that can't load: it stays", "address \(stays.state.url?.absoluteString ?? "none")")

      for (row, own, what) in [("own", newTabs.page, "its own New Tab page"), ("taken", ext.page, "another extension's New Tab page")] {
        let tab = try await open(rows[row], own)
        _ = try? await ctx.js(try ctx.unwrap(app.runtime.browser(for: tab), "its browser"), "(setTimeout(() => chrome.runtime.reload(), 0), true)")
        await closes(tab, "with \(what)")
        // On again, with the New Tab page back, for the next one.
        try await ctx.waitUntil("on again", timeout: 10) { ctx.engine.extensions.installed.first { $0.id == newTabs.id }?.isEnabled == true }
      }
    }

    // Chromium patch 0089: an extension can't pull a Dew page out of its window, or put a tab in with it. Without the
    // patch, tabs.move into a normal window the extension made took the page's tab there (the page left Dew's window)
    // and windows.create({tabId}) gave it a window of its own: Chrome checked only that the tab's window has a Browser.
    // tabs.group of it with another window's tab, made in a third window, is refused before either tab moves.
    // A move within the page's own window, a new tab asked for in it and a copy of it leave it alone either way.
    s.test("dew pages: an extension's tabs.move and windows.create({tabId}) leave a Dew page in its window (patch 0089)",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      try ctx.requireChromiumPatch("dew-pages-keep-their-tab", "0089 (Dew's pages keep their tab)")
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let refused = ["move-to-window", "window-from-tab", "group-across"]
      let ops = refused + ["move-index", "create-in-window", "duplicate"]
      let tree = try await ctx.workspace(d, "Extension tab moves", tree: ops.map { ($0, []) })
      let before = Set(app.library.workspaces.flatMap(\.tabs).map(\.id))
      ctx.onCleanup { for t in app.library.workspaces.flatMap(\.tabs) where !before.contains(t.id) { app.actions.removeTab(t, canUndo: false) } }
      _ = try await ctx.probeExtension()

      for op in ops {
        let id = tree[op]
        try await ctx.clickRow(d, w, id)
        let b = try await ctx.readyBrowser(d, w, id)
        let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "\(op): page tab")
        let c = try ctx.fixture("/tab", ["n": "move-\(op)"])
        app.runtime.navigate(tab, to: c)
        try await ctx.waitUntil("\(op): the extension's page", timeout: 8) { b.state.url == c && !b.state.isLoading }
        _ = try await ctx.waitForJS(b, "document.documentElement.getAttribute('data-dewprobe') === 'cs-ran'", timeout: 15)
        let target = try ctx.fixture("/tab", ["n": "move-target-\(op)"])
        _ = try await ctx.js(b, "document.documentElement.removeAttribute('data-dewprobe-tab-op'), " +
                                "(window.postMessage({type: 'dewprobe-request', what: 'tab-op', op: \(ctx.jsString(op)), " +
                                "url: \(ctx.jsString(target.absoluteString))}, '*'), true)")
        let raw = try await ctx.waitForJS(b, "document.documentElement.getAttribute('data-dewprobe-tab-op')", timeout: 15)
        let r = JSONValue.parse(raw.string ?? "")
        ctx.log("\(op): \(r.brief(600))")
        let was = r["before"], now = r["after"]
        ctx.expect(was["windowId"].int != nil && now["windowId"] == was["windowId"] && now["windowTabs"] == was["windowTabs"],
                   "\(op): the page's tab stays alone in its own window", r.brief(600))
        if refused.contains(op) {
          ctx.expect(r["error"].string == "Tabs can only be moved to and from normal windows.",
                     "\(op): refused with Chrome's own error", r.brief(600))
        }
        if op == "group-across" {
          ctx.expect(r["other"]["windowId"].int != nil && r["other"]["windowId"] == r["other"]["madeWindowId"],
                     "group-across: refused as a whole, the other window's tab stays in its window", r.brief(600))
        }
        // A window or tab the extension made opens as a new page in front: bring this one back before looking.
        await d.e2eSelectTab(id: id)
        _ = await ctx.poll(timeout: 0.5) { b.view.window === w && b.state.url == c && d.e2eBrowser(tabID: id) === b }
        ctx.expect(b.view.window === w && b.state.url == c, "\(op): the page stays in Dew's window, on its address",
                   "window \(b.view.window.map { String(describing: type(of: $0)) } ?? "nil"), \(b.state.url?.absoluteString ?? "nil")")
        ctx.expect(d.e2eBrowser(tabID: id) === b, "\(op): the sidebar page still has its browser")
      }
    }

    // Print preview is Chromium's chrome://print in its own sheet, with its preview in a chrome-untrusted://print frame:
    // both are on the allow-list, so the preview renders (the fixture prints one red square). The sheet is a child of
    // the page's ghost window, which rests below Dew's window: it must come in front of it, or the page dims (Chromium's
    // scrim), the window goes inactive and nothing answers until Esc, with no sheet to see. Printed from Dew (⌘P) and
    // from the page's own Print button (`window.print()`); left open while another page and another workspace show, it
    // comes back in front with its page; Esc closes it and gives the window back; so does the page going elsewhere.
    // Foreground: its windows must be on a shown desktop (on a hidden one, no preview opens).
    s.test("dew pages: print preview renders its preview with every other Chromium page blocked", timeout: 90,
           requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let page = try ctx.fixture("/dew/print-preview.html")
      let away = try await ctx.workspace(d, "Print preview away", tree: [("away", [])])
      let tree = try await ctx.workspace(d, "Print preview", tree: [("page", []), ("other", [])], urls: [page])
      let id = tree["page"]
      try await ctx.clickRow(d, w, id)
      let b = try await ctx.readyBrowser(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
      try await ctx.waitUntil("the page", timeout: 10) { b.state.url == page && !b.state.isLoading }
      // The sheet is a window of its own; its preview shows red once rendered.
      @MainActor func redPoints(_ image: CGImage?, _ window: NSWindow) -> Int {
        guard let image else { return -1 }
        let scale = CGFloat(image.width) / window.frame.width
        var count = 0
        for x in stride(from: 0, to: window.frame.width, by: 6) {
          for y in stride(from: 0, to: window.frame.height, by: 6) {
            guard let p = E2ECapture.pixel(image, atTopLeftPoint: CGPoint(x: x, y: y), scale: scale) else { continue }
            if p.r > 180 && p.g < 90 && p.b < 90 { count += 1 }
          }
        }
        return count
      }
      // Dew's windows on screen, front to back, as the window server stacks them.
      @MainActor func stacked() -> [Int] {
        let pid = ProcessInfo.processInfo.processIdentifier
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        return list.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid }.compactMap { $0[kCGWindowNumber as String] as? Int }
      }
      @MainActor func openSheet(_ how: String, _ start: () async throws -> Void) async throws -> NSWindow {
        let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
        try await start()
        var sheet: NSWindow?
        var red = 0
        do {
          try await ctx.waitUntil("\(how): print preview's sheet with its preview", timeout: 20, poll: 0.5) {
            sheet = NSApp.windows.first { $0.isVisible && !windows.contains(ObjectIdentifier($0)) && $0.frame.width > 200 }
            guard let sheet else { return false }
            red = redPoints(E2ECapture.windowImage(sheet), sheet)
            return red > 200
          }
        } catch {
          ctx.log("\(how): \(sheet.map { "\(type(of: $0)) \($0.frame)" } ?? "no sheet"), \(red) red points")
          if let sheet { ctx.capture(sheet, "\(how) print preview not rendered") }
          throw error
        }
        let shown = try ctx.unwrap(sheet, "sheet")
        ctx.log("\(how): print preview \(red) red points")
        await expectInFront(shown, how)
        return shown
      }
      // In front of Dew's window, with the keyboard: what the person sees and types into.
      @MainActor func expectInFront(_ shown: NSWindow, _ how: String) async {
        var order: [Int] = []
        let inFront = await ctx.poll(timeout: 3) {
          order = stacked()
          guard let s = order.firstIndex(of: shown.windowNumber), let h = order.firstIndex(of: w.windowNumber) else { return false }
          return s < h && shown.isKeyWindow
        }
        if let screen = w.screen { ctx.captureScreen(screen, "\(how) print preview") }
        ctx.expect(inFront, "\(how): print preview's sheet is in front of Dew's window, with the keyboard",
                   "front to back: \(order.map { $0 == shown.windowNumber ? "sheet" : $0 == w.windowNumber ? "Dew's window" : "\($0)" }); sheet key \(shown.isKeyWindow)")
      }
      // With no sheet the page's ghost is below Dew's window (kept above, it would be composited over playing video for
      // good).
      @MainActor func expectGhostBelow(_ when: String) async {
        let ghosts = (w.childWindows ?? []).filter { DewEngineBootstrap.isGhostWindow($0) && $0.isVisible }
        var restOrder: [Int] = []
        let backBelow = await ctx.poll(timeout: 3) {
          restOrder = stacked()
          guard !ghosts.isEmpty, let h = restOrder.firstIndex(of: w.windowNumber) else { return false }
          return ghosts.allSatisfy { g in restOrder.firstIndex(of: g.windowNumber).map { $0 > h } ?? false }
        }
        ctx.expect(backBelow, "\(when) the page's ghost is back below Dew's window",
                   "front to back: \(restOrder.map { n in n == w.windowNumber ? "Dew's window" : ghosts.contains { $0.windowNumber == n } ? "ghost" : "\(n)" }); ghosts \(ghosts.count)")
      }
      // Esc closes it and gives the window back: the page answers again, and its ghost goes back below.
      @MainActor func escape(_ sheet: NSWindow, _ how: String) async throws {
        await E2EInput.press(.escape, in: sheet)
        try await ctx.waitUntil("\(how): Esc closed the preview", timeout: 10) { !sheet.isVisible }
        try await ctx.waitUntil("\(how): Dew's window has the keyboard again", timeout: 5) { w.isKeyWindow }
        let answers = try await ctx.waitForJS(b, "window.__ready === true", timeout: 10)
        ctx.expect(answers == .bool(true), "\(how): after Esc the page answers", "\(answers)")
        await expectGhostBelow("\(how): after Esc")
      }

      let fromDew = try await openSheet("⌘P") { b.printPage() }
      try await self.windowAtRest(ctx, "the preview settled", in: fromDew)
      ctx.capture(fromDew, "print preview")
      // Left open while another page shows (a click in the sidebar) and another workspace: it hides with its page and
      // comes back with it, in front again. The clicks go to the sidebar's row as they are, with the sheet holding the
      // keyboard (`clickRow` would first make Dew's window key).
      @MainActor func clickRowAsIs(_ row: String) async throws {
        let f = try ctx.unwrap(await ctx.rowFrame(d, row), "row frame for \(row)")
        await E2EInput.click(at: NSPoint(x: f.minX + min(70, f.width / 3), y: f.midY), in: w)
      }
      try await clickRowAsIs(tree["other"])
      try await ctx.waitUntil("another page: the preview hides with its page", timeout: 10) {
        d.e2eActiveTabID() == tree["other"] && !fromDew.isVisible
      }
      try await clickRowAsIs(id)
      try await ctx.waitUntil("back on the page: its preview shows again", timeout: 10) { d.e2eActiveTabID() == id && fromDew.isVisible }
      await expectInFront(fromDew, "back from another page")
      await d.e2eSelectWorkspace(id: away.ws)
      try await ctx.waitUntil("another workspace: the preview hides with its page", timeout: 10) {
        d.e2eCurrentWorkspaceID() == away.ws && !fromDew.isVisible
      }
      await d.e2eSelectWorkspace(id: tree.ws)
      try await ctx.waitUntil("back in the workspace: the preview shows again", timeout: 10) {
        d.e2eCurrentWorkspaceID() == tree.ws && fromDew.isVisible
      }
      await expectInFront(fromDew, "back from another workspace")
      try await escape(fromDew, "⌘P")

      // The page's own Print button: window.print().
      let fromPage = try await openSheet("Print button") { try await clickInPage(ctx, b, w, "document.getElementById('print')") }
      // The preview closes with the page going elsewhere.
      let after = try ctx.fixture("/tab", ["n": "after-print"])
      app.runtime.navigate(tab, to: after)
      try await ctx.waitUntil("the preview closed", timeout: 10) { !fromPage.isVisible && b.state.url == after }
    }

    // Every profile but Personal is its own Chromium profile, with the blocklist and allow-list too: its extension
    // management (Chromium's chrome://extensions, hidden) and dew://extensions in its workspaces still work.
    s.test("dew pages: a workspace on another profile manages its extensions and opens dew://extensions", timeout: 120,
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let profile = app.actions.createProfile(name: "E2E Chromium pages \(Int.random(in: 1000...9999))")
      ctx.onCleanup { app.actions.deleteProfile(profile.id) }
      let tree = try await ctx.workspace(d, "Another profile's pages", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
      let ws = try ctx.unwrap(UUID(uuidString: tree.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      let tab = try ctx.unwrap(UUID(uuidString: tree["a"]).flatMap { app.library.tab(withID: $0) }, "tab")
      try await ctx.clickRow(d, w, tree["a"])
      app.actions.setProfile(profile.id, for: ws)
      try await ctx.waitUntil("a browser in the profile's own Chromium profile", timeout: 60, poll: 0.1) {
        app.runtime.browser(for: tab)?.profile == profile.engineProfile && tab.liveState.loadState == .loaded(nil)
      }
      var listed: [ExtensionInfo]?
      try await ctx.waitUntil("the profile's extension management answers", timeout: 40, poll: 0.5) {
        listed = await DewEngineBootstrap.isolatedProfileExtensions(app.engine, profileID: profile.id.uuidString)
        return listed != nil
      }
      ctx.log("the profile's extensions: \(listed?.count ?? -1)")
      let b = try ctx.unwrap(app.runtime.browser(for: tab), "browser")
      app.runtime.navigate(tab, to: try ctx.unwrap(URL(string: "dew://extensions"), "dew://extensions"))
      let page = try await ctx.waitForJS(b, "location.href.startsWith('chrome://extensions') && !!document.querySelector('extensions-manager')", timeout: 15)
      ctx.expect(page == .bool(true), "dew://extensions in the profile's workspace: Chromium's extensions page", "\(page)")
      ctx.expect(b.state.lastError == nil, "no error", "\(b.state.lastError.map { "\($0.code)" } ?? "none")")
    }

    // devtools:// typed opens Dew's stand-in (above); Dew's own Show DevTools opens DevTools its own way, never through a
    // load, so its front end still loads.
    s.test("dew pages: Show DevTools still opens DevTools with every Chromium page blocked", timeout: 60,
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let tree = try await ctx.workspace(d, "DevTools", tree: [("page", [])])
      try await ctx.clickRow(d, w, tree["page"])
      let b = try await ctx.readyBrowser(d, w, tree["page"])
      DewEngineBootstrap.setDevToolsDockSide(b, "undocked")   // its own window, with an engine that docks it too
      let before = Set(NSApp.windows.map(ObjectIdentifier.init))
      b.showDevTools()
      @MainActor func frontEnds() async -> [String] {
        let (result, _) = await DewEngineBootstrap.devTools(b, method: "Target.getTargets", params: nil)
        return (JSONValue.parse(result ?? "")["targetInfos"].array ?? []).compactMap { $0["url"].string }
          .filter { $0.hasPrefix("devtools://devtools/bundled/") }
      }
      var found: [String] = []
      try await ctx.waitUntil("DevTools' front end loaded", timeout: 15, poll: 0.5) {
        found = await frontEnds()
        return !found.isEmpty
      }
      ctx.log("DevTools front end: \(found.map { String($0.prefix(60)) })")
      // Its window shows with the front end (before it, on an engine that can dock DevTools: Chromium shows it once the
      // front end has loaded, patch 0057).
      var window: NSWindow?
      _ = await ctx.poll(timeout: 5) {
        window = NSApp.windows.first { !before.contains(ObjectIdentifier($0)) && $0.isVisible }
        return window != nil
      }
      ctx.expect(window != nil, "DevTools' window shows")
      if let window {
        await ctx.sleep(1.5)  // Capture timing: DevTools' front end paints in the engine, nothing Dew can wait on
        ctx.capture(window, "devtools window")
        window.close()
      }
    }

    // Last, apart: Chromium's commands for the whole browser (quit, crash it). Through Dew's stand-in they fail like any
    // page; Chromium would refuse them itself anyway with every Chromium page blocked. If Dew dies here, the last "about
    // to" line says which.
    s.test("dew pages: zz Chromium's browser commands fail like a page, typed or as a new page, and Dew still runs", timeout: 120,
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Browser commands", tree: [("page", [])])
      let id = tree["page"]
      try await ctx.clickRow(d, w, id)
      let b = try await ctx.readyBrowser(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
      let code = Int(DewBlockedPageNetError)
      let before = Set(app.library.workspaces.flatMap(\.tabs).map(\.id))
      ctx.onCleanup { for t in app.library.workspaces.flatMap(\.tabs) where !before.contains(t.id) { app.actions.removeTab(t, canUndo: false) } }
      let start = try ctx.fixture("/tab", ["n": "browser-commands"])
      for address in ["chrome://quit", "chrome://inducebrowsercrashforrealz", "chrome://crash/browser/use-after-free",
                      "about://inducebrowsercrashforrealz"] {
        let url = try ctx.unwrap(URL(string: address), address)
        ctx.log("about to load \(address)")
        app.runtime.navigate(tab, to: start)
        try await ctx.waitUntil("the web page before \(address)", timeout: 8) { b.state.url == start && !b.state.isLoading && b.state.lastError == nil }
        app.runtime.navigate(tab, to: url)
        try await ctx.waitUntil("\(address): Dew's card", timeout: 8) {
          b.state.lastError?.code == code && b.state.lastError?.failedURL == url && !b.state.isLoading
        }
        ctx.expect(b.state.url == url, "\(address): the page keeps it", "\(b.state.url?.absoluteString ?? "nil")")
        ctx.log("about to open \(address) as a new page")
        let newID = await d.e2eCreateTab(url: url, workspaceID: tree.ws, parentID: nil, select: true)
        try await ctx.waitUntil("its browser", timeout: 10) { d.e2eBrowser(tabID: newID) != nil }
        let nb = try ctx.unwrap(d.e2eBrowser(tabID: newID), "new page's browser")
        try await ctx.waitUntil("\(address) as a new page: Dew's card", timeout: 8) {
          nb.state.lastError?.code == code && nb.state.lastError?.failedURL == url && !nb.state.isLoading
        }
        await d.e2eSelectTab(id: id)
        ctx.log("survived \(address)")
      }
      let after = try ctx.fixture("/tab", ["n": "after-commands"])
      app.runtime.navigate(tab, to: after)
      try await ctx.waitUntil("Dew still loads pages", timeout: 8) { b.state.url == after && b.state.lastError == nil && !b.state.isLoading }
    }
  }

  /// An unpacked extension with a page of its own (and `untitled.html`, which has no title), uninstalled at the end. It opens the page again as it starts when the
  /// page asked for that (`reopen` in its storage). `adding`: manifest keys on top.
  @MainActor
  static func ownPagesExtension(_ ctx: E2EContext, adding: [String: Any] = [:]) async throws -> (id: String, page: URL) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-own-page-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let reopen = "chrome.storage.local.get('reopen').then(async ({reopen}) => { if (!reopen) return; " +
      "await chrome.storage.local.remove('reopen'); chrome.tabs.create({url: chrome.runtime.getURL('page.html')}) })"
    let manifest: [String: Any] = ["manifest_version": 3, "name": "Dew E2E Own Page", "version": "1.0", "permissions": ["storage"],
                                   "background": ["service_worker": "sw.js"]]
    try JSONSerialization.data(withJSONObject: manifest.merging(adding) { $1 }).write(to: folder.appendingPathComponent("manifest.json"))
    for (name, text) in [
      "sw.js": reopen,
      "page.html": "<!doctype html><title>Own page</title><h1>Extension page</h1>",
      "untitled.html": "<!doctype html><h1>Extension page</h1>",
    ] { try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8) }
    let id = try await ctx.engine.extensions.loadUnpacked(at: folder)
    ctx.onCleanup {
      _ = try? await ctx.engine.extensions.uninstall(id)
      try? FileManager.default.removeItem(at: folder)
    }
    await ctx.engine.extensions.refresh()
    return (id, try ctx.unwrap(URL(string: "chrome-extension://\(id)/page.html"), "the extension's own page"))
  }
}
