import AppKit
import DewCore
import DewEngine

/// Using a web page, against the real engine: a site's question goes with the document that asked.
extension UISuites {
  func addPageSweepTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]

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
  }
}
