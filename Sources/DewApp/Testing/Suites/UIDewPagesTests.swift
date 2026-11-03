import AppKit
import DewCore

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
  }
}
