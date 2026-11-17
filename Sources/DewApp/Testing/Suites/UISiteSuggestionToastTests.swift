import AppKit
import DewCore
import SwiftUI

/// A site's suggestion as a one-time quiet toast at a calm moment, then the top of its site menu, on a real site's
/// page; never the command bar's row. The suggestion is an "always open in" rule, from links moved there 3 times.
extension UISuites {
  func addSiteSuggestionToastTests(_ s: E2ESuite) {
    s.test("suggestions: a site's suggestion as a one-time toast and its site menu, never the command bar's row, on a real site",
           timeout: 90, requires: [.shellDriver, .foreground, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let suggestions = try ctx.unwrap(app.services.suggestions, "suggestions")
      let commands = try ctx.unwrap(app.commandSystem, "commands")
      let env = commands.env
      app.setBoolPreference(.suggestions, true)
      app.toasts.clearAll()
      ctx.onCleanup {
        env.modals.dismiss()
        suggestions.reset()
      }
      let url = try ctx.unwrap(URL(string: "https://en.wikipedia.org/wiki/Photosynthesis"), "url")
      let host = "en.wikipedia.org"
      let read = try await ctx.workspace(d, "Reading", tree: [("p", [])], urls: [url])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: read.ws) }
      let work = try await ctx.workspace(d, "Work", tree: [], urls: [])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: work.ws) }
      let workWS = try ctx.unwrap(UUID(uuidString: work.ws).flatMap(app.library.workspace(withID:)), "Work")
      await d.e2eSelectWorkspace(id: read.ws)
      try await ctx.clickRow(d, w, read["p"])
      let tab = try ctx.unwrap(app.focusedTab, "the page")
      try await ctx.waitUntil("Wikipedia's page loaded", timeout: 20) { if case .loaded = tab.liveState.loadState { true } else { false } }
      suggestions.reset()
      for _ in 0..<3 { suggestions.record(.linkMoved(host: host, to: workWS.id)) }
      let title = "Open \(host) links in \(workWS.displayTitle)?"

      // The toast: once, at a calm moment on the page.
      w.makeKeyAndOrderFront(nil)
      app.siteSuggestionToaster.schedule()
      let id = "suggestion.\(LinkRuleSuggestions.kind)|\(host)|\(workWS.id.uuidString)"
      try await ctx.waitUntil("the toast, after a calm moment", timeout: 8) { app.toasts.toasts.contains { $0.id == id } }
      let toast = try ctx.unwrap(app.toasts.toasts.first { $0.id == id }, "the toast")
      ctx.expectEqual(toast.title, title, "its words")
      ctx.expectEqual(toast.action?.title, "Always open in \(workWS.displayTitle)", "its action")
      ctx.expectEqual(toast.secondaryAction?.title, "Not now", "and Not now")
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "site-suggestion-toast")
      // Never the command bar's row, the site in front or not.
      let bar = try LazySearchClimbBar(ctx: ctx, window: w)
      try await bar.open()
      ctx.expect(bar.model?.flatOptions.contains { if case .suggestion = $0.action { true } else { false } } == false, "not the bar's row")
      bar.close()
      // Its ✕ only hides it: no second toast, and it's still in the site menu.
      app.toasts.dismiss(id: id)
      ctx.expect(!suggestions.memory.done.contains(String(id.dropFirst("suggestion.".count))), "hidden, not dropped")
      app.siteSuggestionToaster.schedule()
      await ctx.sleep(4)
      ctx.expect(!app.toasts.toasts.contains { $0.id == id }, "once")

      // Then the top of its site menu.
      let menu = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
      menu.isReleasedWhenClosed = false
      ctx.env.registerOwnWindow(menu)
      ctx.onCleanup { menu.orderOut(nil) }
      menu.contentView = NSHostingView(rootView: commands.sitePreferencesPopover(host: url.host(), pageURL: url, tabID: tab.id)
        .environment(app.palette).background(Color(nsColor: .windowBackgroundColor)))
      menu.orderFront(nil)
      _ = try await ctx.visibleControl("sitePreferences.suggestion.take", in: menu, "the site menu's suggestion")
      try await E2EWindowHelpers.captureBothAppearances(ctx, menu, "site-suggestion-menu")
      menu.orderOut(nil)

      // A subdomain's zoom: en.wikipedia.org's own setting changes, never wikipedia.org's.
      var day = 1.0
      suggestions.now = { Date().addingTimeInterval(day * 86_400) }
      ctx.onCleanup { suggestions.now = { Date() } }
      suggestions.reset()
      suggestions.noteAnotherMac()
      suggestions.record(.zoomed(host: host))
      day = 2
      for _ in 0..<3 { env.run(.zoomIn) }
      ctx.onCleanup { env.run(.zoomReset) }
      let offered = try ctx.unwrap(suggestions.offer(at: .site(SiteMatching.site(of: host))), "the zoom's suggestion")
      ctx.expect(offered.title.contains(host), "it names the host", offered.title)
      // Each read from a fresh editor: an editor made before a change reads what it saw then.
      @MainActor func zoom(of host: String) -> Double? { commands.sitePreferenceEditor(host: host, privateProfile: nil)?.zoomFactorSetting }
      let parentBefore = zoom(of: "wikipedia.org")
      ctx.onCleanup { commands.sitePreferenceEditor(host: host, privateProfile: nil)?.setZoomFactor(nil) }
      suggestions.take(offered)
      try await ctx.waitUntil("en.wikipedia.org's own zoom", timeout: 3) { zoom(of: host) != nil }
      ctx.expect(zoom(of: "wikipedia.org") == parentBefore, "wikipedia.org's untouched")
    }
  }
}
