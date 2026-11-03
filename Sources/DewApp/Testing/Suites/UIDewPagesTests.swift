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
  }
}
