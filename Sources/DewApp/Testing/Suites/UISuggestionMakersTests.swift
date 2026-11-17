import AppKit
import DewCore
import SwiftUI

/// The suggestions made from what the person did: the address checked on 3 days offers the
/// website name in the top bar (the command bar's row); links from another app moved to one workspace 3 times offer an
/// "always open in" rule in that site's site menu (and its one-time toast: `UISiteSuggestionToastTests`); a site zoomed
/// with ⌘+ on 2 days, on an account with another Mac, offers its zoom for the other Macs in its site menu. Each is taken
/// with a toast and Undo. The suggestions' clock moves a day between them (one a day).
extension UISuites {
  func addSuggestionMakersTests(_ s: E2ESuite) {
    s.test("suggestions: the website name in the top bar, an always open in rule, and a site's zoom for your other Macs, from what you did",
           timeout: 90, requires: [.shellDriver]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let services = app.services
      let suggestions = try ctx.unwrap(services.suggestions, "suggestions")
      let commands = try ctx.unwrap(app.commandSystem, "commands")
      let env = commands.env
      var day = 0.0
      suggestions.now = { Date().addingTimeInterval(day * 86_400) }
      suggestions.reset()
      let ownTitleBar = app.preferences.showURLInTitleBar
      app.setBoolPreference(.showUrlInTitleBar, false)
      app.setBoolPreference(.suggestions, true)
      ctx.onCleanup {
        env.modals.dismiss()
        suggestions.reset()
        suggestions.now = { Date() }
        app.setBoolPreference(.showUrlInTitleBar, ownTitleBar)
      }
      let page = try ctx.fixture("/nav/a.html")
      let host = try ctx.unwrap(PagePreference.normalizedHost(page.host()), "the fixture's host")
      let here = try await ctx.workspace(d, "Suggest here", tree: [("a", [])], urls: [page])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: here.ws) }
      let hereWS = try ctx.unwrap(UUID(uuidString: here.ws).flatMap(app.library.workspace(withID:)), "workspace")
      await d.e2eSelectWorkspace(id: here.ws)
      try await ctx.clickRow(d, w, here["a"])
      let bar = try LazySearchClimbBar(ctx: ctx, window: w)
      @MainActor func barRow() -> LazySearchOption? {
        bar.model?.flatOptions.first { if case .suggestion = $0.action { true } else { false } }
      }

      // 1. Copy link on 3 days of a week: the website name in the top bar.
      for d in [0.0, 2, 4] {
        day = d
        env.run(.copyLinkMainPage)
      }
      try await bar.open()
      try await ctx.waitUntil("the website name's row", timeout: 3) { barRow()?.title == "Show the website name in the top bar?" }
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "suggestion-website-name")
      let i = try ctx.unwrap(bar.model?.flatOptions.firstIndex { $0.id == barRow()?.id }, "its index")
      bar.model?.choose(at: i)
      try await ctx.waitUntil("taken: the top bar shows the website name", timeout: 3) { app.preferences.showURLInTitleBar }
      ctx.expect(app.toasts.toasts.contains { $0.title == "The top bar shows the website name" }, "its toast, with Undo")
      app.undo()
      try await ctx.waitUntil("Undo puts it back", timeout: 3) { !app.preferences.showURLInTitleBar }

      // 2. Links from other apps to the site, moved to Work 3 times: an always open in rule, in the site's site menu
      // (and once as a toast), never the command bar's row.
      day = 5
      let work = try await ctx.workspace(d, "Suggest work", tree: [], urls: [])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: work.ws) }
      let workWS = try ctx.unwrap(UUID(uuidString: work.ws).flatMap(app.library.workspace(withID:)), "Work")
      for n in 0..<3 {
        let link = try ctx.fixture("/nav/b.html", ["n": "\(n)"])
        let tab = try ctx.unwrap(app.actions.createTab(in: hereWS, url: link), "a link from another app")
        tab.liveState.cameFromOtherApp = true
        app.actions.moveTab(tab, to: workWS)
      }
      // Moving them can take the window to another workspace: back to the site's page.
      await d.e2eSelectWorkspace(id: here.ws)
      try await ctx.clickRow(d, w, here["a"])
      bar.close()
      try await bar.open()
      await ctx.sleep(0.3)
      ctx.expect(barRow() == nil, "a site's suggestion isn't the command bar's row", barRow()?.title ?? "")
      bar.close()
      let page0 = try ctx.unwrap(app.focusedTab, "the page")
      let menu = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
      menu.isReleasedWhenClosed = false
      ctx.env.registerOwnWindow(menu)
      ctx.onCleanup { menu.orderOut(nil) }
      @MainActor func showSiteMenu(_ tabID: UUID) {
        menu.contentView = NSHostingView(rootView: commands.sitePreferencesPopover(host: page.host(), pageURL: page, tabID: tabID)
          .environment(app.palette).background(Color(nsColor: .windowBackgroundColor)))
        menu.orderFront(nil)
      }
      app.toasts.clearAll()
      showSiteMenu(page0.id)
      _ = try await ctx.visibleControl("sitePreferences.suggestion.take", in: menu, "the rule's suggestion")
      ctx.expectEqual(suggestions.offer(at: .site(SiteMatching.site(of: host)))?.title, "Open \(host) links in \(workWS.displayTitle)?", "its words")
      try await E2EWindowHelpers.captureBothAppearances(ctx, menu, "suggestion-link-rule")
      let takeRule = try await ctx.visibleControl("sitePreferences.suggestion.take", in: menu, "Always open in")
      await E2EInput.click(at: NSPoint(x: takeRule.midX, y: takeRule.midY), in: menu)
      try await ctx.waitUntil("an always open in rule", timeout: 3) {
        app.library.linkRules.contains { $0.text == host && $0.workspaceID == workWS.id }
      }
      menu.orderOut(nil)
      app.undo()
      try await ctx.waitUntil("Undo takes it away", timeout: 3) { !app.library.linkRules.contains { $0.text == host } }

      // 3. The site zoomed with ⌘+ on 2 days, and another Mac on the account: its zoom for the other Macs, in its site menu.
      suggestions.noteAnotherMac()
      for d in [6.0, 7] {
        day = d
        env.run(.zoomIn)
      }
      env.run(.zoomIn)
      let tab = try ctx.unwrap(app.focusedTab, "the page")
      let percent = try ctx.unwrap(app.runtime.browser(for: tab).map { Int((pow(1.2, $0.state.zoomLevel) * 100).rounded()) }, "its zoom")
      ctx.onCleanup { env.run(.zoomReset) }
      ctx.expect(percent > 100, "zoomed in", "\(percent)")
      app.toasts.clearAll()
      showSiteMenu(tab.id)
      _ = try await ctx.visibleControl("sitePreferences.suggestion.take", in: menu, "the zoom's suggestion")
      try await E2EWindowHelpers.captureBothAppearances(ctx, menu, "suggestion-zoom")
      let take = try await ctx.visibleControl("sitePreferences.suggestion.take", in: menu, "Keep it everywhere")
      await E2EInput.click(at: NSPoint(x: take.midX, y: take.midY), in: menu)
      let editor = try ctx.unwrap(commands.sitePreferenceEditor(host: host, privateProfile: nil), "the host's settings")
      try await ctx.waitUntil("the host's synced zoom", timeout: 3) { editor.zoomPercent == percent }
      // Undo puts back no setting at all, not a pinned 100%.
      app.undo()
      try await ctx.waitUntil("Undo: no zoom of its own", timeout: 3) { editor.zoomFactorSetting == nil }
    }
  }
}
