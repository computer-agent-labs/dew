import AppKit
import DewCore
import DewEngine

/// Using a web page, against the real engine: ⌘+ zoom stays with its site, a site's question goes with the document
/// that asked, and Print prints a Peek.
extension UISuites {
  func addPageSweepTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]

    // Chromium remembers ⌘+ / ⌘− per site. The fixtures' 127.0.0.1 and localhost are two sites on one server.
    s.test("page: ⌘+ zoom stays with its site when the page comes from another zoomed site", requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let home = try ctx.fixture("/nav/a.html")
      let ip = try ctx.unwrap(home.host(), "the fixtures' host"), other = "localhost"
      @MainActor func on(_ host: String, _ path: String) throws -> URL {
        var c = try ctx.unwrap(URLComponents(url: try ctx.fixture(path), resolvingAgainstBaseURL: false), "url")
        c.host = host
        return try ctx.unwrap(c.url, "url")
      }
      let ids = try await ctx.workspace(d, "Zoom per site", tree: [("t", [])], urls: [home])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let b = try await ctx.readyBrowser(d, w, tabID)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      let cmdPlus = Foundation.log(1.1) / Foundation.log(1.2)
      @MainActor func go(_ url: URL) async throws {
        b.load(url)
        let host = ctx.jsString("\(url.host() ?? ""):\(url.port ?? 0)")
        try await ctx.waitForJS(b, "location.host === \(host) && location.pathname === \(ctx.jsString(url.path)) && window.__ready === true")
        // The page's level is read again once it has loaded.
        try await ctx.waitUntil("loaded", timeout: 10) { !b.state.isLoading }
        await ctx.sleep(0.5)
      }
      ctx.onCleanup {
        // Both sites back to 100 % (Chromium keeps them in the test profile).
        for host in [other, ip] {
          guard let url = try? on(host, "/nav/a.html") else { continue }
          b.load(url)
          _ = await ctx.poll(timeout: 5) { b.state.url?.host() == host && !b.state.isLoading }
          app.zoom(tab.id, .reset)
          _ = await ctx.poll(timeout: 2) { abs(b.state.zoomLevel) < 0.01 }
        }
      }

      try await go(try on(other, "/nav/b.html"))
      app.zoom(tab.id, .zoomIn)
      try await ctx.waitUntil("\(other) at 110 %", timeout: 5) { abs(b.state.zoomLevel - cmdPlus) < 0.01 }
      try await go(try on(ip, "/nav/c.html"))
      ctx.expect(abs(b.state.zoomLevel) < 0.01, "\(ip), never zoomed, is at 100 %", "level \(b.state.zoomLevel)")
      app.zoom(tab.id, .zoomIn)
      try await ctx.waitUntil("\(ip) at 110 %", timeout: 5) { abs(b.state.zoomLevel - cmdPlus) < 0.01 }
      // Back on the first site from a zoomed one: its own 110 % (the last site's level set it to 100 %).
      try await go(try on(other, "/nav/a.html"))
      ctx.expect(abs(b.state.zoomLevel - cmdPlus) < 0.01, "\(other) is still at its 110 %", "level \(b.state.zoomLevel)")
    }

    // Chromium drops a site's question when its document goes: the card goes with it.
    s.test("page: a site's question goes when its page reloads; Don't allow without Remember asks again", requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      // A site of its own each run: Chromium keeps a site's answers in the test profile across runs, and other tests answer
      // this page's questions on the fixtures' host.
      var page = try ctx.unwrap(URLComponents(url: try ctx.fixture("/agent/permissions.html"), resolvingAgainstBaseURL: false), "url")
      page.host = "q\(UUID().uuidString.prefix(8).lowercased()).localhost"
      let ids = try await ctx.workspace(d, "Page questions", tree: [("t", [])], urls: [try ctx.unwrap(page.url, "url")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let b = try await ctx.readyBrowser(d, w, tabID, fixtureReady: false)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      @MainActor func questions() -> [(ModalPresenter, ModalPresenter.Modal)] {
        app.allWindows.map(\.modals).flatMap { presenter in  // every window's, the main one's included
          presenter.stack.filter { $0.isPermissionPrompt && presenter.asker(of: $0) == tab.id }.map { (presenter, $0) }
        }
      }
      @MainActor func answer(_ decision: PermissionDecision, remember: Bool) throws {
        let (presenter, modal) = try ctx.unwrap(questions().last, "the question")
        guard case .permission(let request, _) = modal else { try ctx.fail("not a permission question: \(modal.id)") }
        request.respond(decision, remember: remember)
        presenter.remove(id: modal.id)
      }
      @MainActor func ask() async throws {
        _ = try await ctx.js(b, "delete __answers.notify, document.getElementById('notify').click(), 1", userGesture: true)
      }
      @MainActor func asked(_ what: String) async throws {
        guard await ctx.poll(timeout: 5, { questions().count == 1 }) else {
          let heard = try? await ctx.js(b, "String(__answers.notify) + ', ' + Notification.permission").string
          try ctx.fail("\(what): \(questions().count) questions; the page heard \(heard ?? "?")")
        }
      }
      @MainActor func reload() async throws {
        // Marks the document going, so the wait reads the reloaded one, not the last.
        _ = try await ctx.js(b, "window.__before = 1")
        app.runtime.reload(tab)
        try await ctx.waitForJS(b, "!window.__before && typeof __answers === 'object' && document.readyState === 'complete'")
      }
      ctx.onCleanup {
        for (presenter, modal) in questions() {
          if case .permission(let r, _) = modal { r.respond(.dismiss, remember: false) }
          presenter.remove(id: modal.id)
        }
      }

      try await ask()
      try await asked("the site asks")
      try await reload()
      try await ctx.waitUntil("the reloaded page's question went", timeout: 3) { questions().isEmpty }
      try await ask()
      try await asked("asked again after the reload")

      // Don't allow, Remember off (as the card opens): nothing kept, the site may ask again.
      try answer(.deny, remember: false)
      try await ctx.waitForJS(b, "__answers.notify !== undefined", timeout: 5)
      try await reload()
      ctx.expectEqual(try await ctx.js(b, "Notification.permission").string, "default", "Don't allow without Remember isn't kept")
      try await ask()
      try await asked("asked again after a Don't allow without Remember")

      // Don't allow with Remember: kept, the site doesn't ask.
      try answer(.deny, remember: true)
      try await ctx.waitForJS(b, "__answers.notify === 'denied'", timeout: 5)
      try await reload()
      ctx.expectEqual(try await ctx.js(b, "Notification.permission").string, "denied", "Don't allow with Remember is kept")
      try await ask()
      try await ctx.waitForJS(b, "__answers.notify === 'denied'", timeout: 5)
      ctx.expect(questions().isEmpty, "not asked again")
    }

    // A Peek's own keys have no ⌘P: File › Print is what prints, and the Peek is the page in front.
    s.test("page: File › Print prints the Peek over a page, not the page under it", requires: web) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Print a Peek", tree: [("t", [])], urls: [try ctx.fixture("/popup/links.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let b = try await ctx.readyBrowser(d, w, tabID, fixtureReady: false)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      let peekLinks = app.preferences.peekLockedPageLinks
      tab.locked = true
      tab.lockedURL = tab.url
      app.preferences.peekLockedPageLinks = true
      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.modals.current, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      ctx.onCleanup {
        if let handle = peek() { app.runtime.closePopup(handle); app.modals.dismissPopup(browserID: handle.id) }
        tab.locked = false
        app.preferences.peekLockedPageLinks = peekLinks
      }
      ctx.expect(app.printTarget(tab.id)?.id == b.id, "no Peek: the page")
      _ = try await ctx.js(b, "document.getElementById('blank').click(), 1", userGesture: true)
      try await ctx.waitUntil("a Peek shows", timeout: 6) { peek() != nil }
      let shown = try ctx.unwrap(peek(), "the Peek")
      ctx.expect(app.printTarget(tab.id)?.id == shown.id, "the Peek is printed", "\(String(describing: app.printTarget(tab.id)?.id))")
    }
  }
}
