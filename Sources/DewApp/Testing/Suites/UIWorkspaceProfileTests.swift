import AppKit
import DewCore

/// Workspace profiles: toggling Separate Profiles / Incognito
/// moves the shown page to the new profile at once — a new browser in the new cookie jar, embedded in the pane.
extension UISuites {
  func addWorkspaceProfileTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .foreground, .fixtures, .realEngine]

    s.test("workspace settings: Separate Profiles / Incognito move the shown page to the new profile (own cookies, shown in the pane)",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let page = try await ctx.workspace(d, "Profiles", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let ws = try ctx.unwrap(UUID(uuidString: page.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      let tab = try ctx.unwrap(UUID(uuidString: page["a"]).flatMap { app.library.tab(withID: $0) }, "tab")
      let host = tab.url?.host() ?? "127.0.0.1"
      ctx.onCleanup {
        app.actions.editWorkspace(ws, ownProfile: false, isPrivate: false, userInitiated: false)
        await app.engine.deleteProfileData(.isolated(id: ws.id.uuidString))
        await app.engine.deleteWebsiteData(sites: [host], profile: .shared)
      }
      try await ctx.clickRow(d, w, page["a"])
      try await ctx.waitUntil("the fixture page loaded", timeout: 10) { tab.liveState.loadState == .loaded(nil) }
      let first = try ctx.unwrap(app.runtime.browser(for: tab), "page browser")
      ctx.expectEqual(first.profile, .shared, "a new workspace uses the shared profile")
      let cookie = "e2eprof\(Int.random(in: 1000...9999))"
      _ = try await first.evaluateJavaScript("document.cookie = '\(cookie)=1; path=/'; true")

      /// Waits for the page's new browser in `expected`, embedded in the main window's pane and loaded.
      @MainActor func moved(from old: any BrowserHandle, to expected: ProfileKind, _ label: String) async throws -> (any BrowserHandle, String) {
        try await ctx.waitUntil("\(label): a new browser in \(expected)", timeout: 5) {
          guard let b = app.runtime.browser(for: tab) else { return false }
          return b !== old && b.profile == expected
        }
        let b = try ctx.unwrap(app.runtime.browser(for: tab), "new browser")
        try await ctx.waitUntil("\(label): the pane shows the new browser", timeout: 5) { b.view.window === w && b.view.superview != nil }
        try await ctx.waitUntil("\(label): the page loaded again", timeout: 10) { tab.liveState.loadState == .loaded(nil) }
        _ = ctx.capture(w, "profiles-\(label)")
        let cookies = try await b.evaluateJavaScript("document.cookie") ?? ""
        ctx.log("\(label): profile=\(b.profile) url=\(b.state.url?.absoluteString ?? "nil") cookies=\(cookies)")
        return (b, cookies)
      }

      app.actions.editWorkspace(ws, ownProfile: true, userInitiated: false)
      let (separate, c1) = try await moved(from: first, to: .isolated(id: ws.id.uuidString), "separate-on")
      ctx.expect(!c1.contains(cookie), "Separate Profiles: the page has the workspace's own cookies", c1)
      ctx.expectEqual(separate.state.url?.path, "/nav/a.html", "same page reloaded")

      app.actions.editWorkspace(ws, ownProfile: false, userInitiated: false)
      let (shared, c2) = try await moved(from: separate, to: .shared, "separate-off")
      ctx.expect(c2.contains(cookie), "Separate Profiles off: back to the shared cookies", c2)

      app.actions.editWorkspace(ws, isPrivate: true, userInitiated: false)
      let (priv, c3) = try await moved(from: shared, to: .incognito(id: tab.id.uuidString), "incognito-on")
      ctx.expect(!c3.contains(cookie), "Incognito: the page has cookies of its own", c3)

      // The popover's Incognito switch off (Separate Profiles was shown on while private and stays on).
      app.actions.editWorkspace(ws, ownProfile: true, isPrivate: false, userInitiated: false)
      _ = try await moved(from: priv, to: .isolated(id: ws.id.uuidString), "incognito-off")
    }
  }
}
