import AppKit
import DewCore

/// Air Traffic (2026-10-28/29): "always open in" rules typed in Preferences › External links send links from other
/// apps to their workspace (in its profile, after a redirect too); a page already open there is shown, and stays there
/// when another workspace is picked (a copy goes); one link mini-window at a time; previews skipped for rule links with a
/// toast to change it; "Keep in" follows a click to a site with a rule; an archived workspace's rules are paused.
extension UISuites {
  func addAirTrafficTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]

    s.test("air traffic: a rule typed in Settings › Pages & Links sends links from other apps to its workspace, in its profile, after a redirect too; the same link again shows the open page, which stays when another workspace is picked (a copy goes there)",
           timeout: 90, requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let site = AirTraffic(ctx: ctx, app: app)
      let (rulesWS, profile) = try await site.ruleWorkspace(d)
      let here = try await ctx.workspace(d, "Air traffic here", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: here.ws) }
      let hereWS = try ctx.unwrap(UUID(uuidString: here.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      try await ctx.clickRow(d, w, here["a"])

      // Preferences › External links: "localhost" typed in the new rule's field and Return: a rule for the workspace shown.
      env.modals.present(.accountPreferences(.pagesAndLinks))
      ctx.onCleanup { env.modals.dismiss() }
      let field = try await ctx.visibleControl("preferences.linkRules.new.text", in: w, "the new rule's field")
      await E2EInput.click(at: NSPoint(x: field.midX, y: field.midY), in: w)
      try await ctx.waitUntil("typing goes to the field", timeout: 2) { w.firstResponder is NSTextView }
      await E2EInput.type(AirTraffic.site, in: w)
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("the rule is saved and listed", timeout: 3) {
        app.library.linkRules.contains { $0.text == AirTraffic.site && $0.workspaceID == hereWS.id && $0.match == .contains }
          && E2EViewFrames.frame("preferences.linkRules.row.\(AirTraffic.site)", in: w) != nil
      }
      _ = ctx.capture(w, "preferences-external-links-rules")
      env.modals.dismiss()
      // Its workspace changed (as its row's menu does) to the one on a profile of its own.
      var rule = try ctx.unwrap(app.library.linkRules.first { $0.text == AirTraffic.site }, "the rule")
      rule.workspaceID = rulesWS.id
      app.library.updateLinkRule(rule)

      // A link from another app: previewed, in the rule's workspace, loaded in its profile.
      let url = try site.url("/nav/b.html", "link")
      delegate.open(url)
      let page = try await site.preview(d, url, in: rulesWS)
      try await ctx.waitUntil("the page loaded in the rule's profile", timeout: 10) {
        app.runtime.browser(for: page)?.profile == profile.engineProfile && page.liveState.loadState == .loaded(nil)
      }

      // The same link again before it's kept: still the link's own page (another workspace would move it).
      delegate.open(url)
      ctx.expect(app.effects.miniWindows.isOpen(page) && !app.effects.miniWindows.showsAlreadyOpenPage(page), "still the link's own page")
      app.effects.returnFromMiniWindow(page)
      try await ctx.waitUntil("kept in the rule's workspace", timeout: 3) { !app.effects.miniWindows.isOpen(page) && page.workspace === rulesWS }

      // Once kept, the same link again: the open page, not a copy.
      delegate.open(url)
      let mini = try await site.preview(d, url, in: rulesWS)
      ctx.expect(mini === page, "the page already open")
      ctx.expectEqual(rulesWS.tabs.filter { $0.url == url }.count, 1, "no copy")
      let window = try ctx.unwrap(d.e2eMiniWindow(tabID: page.id.uuidString), "its mini-window")
      let chevron = try await ctx.visibleControl("miniWindow.openIn.list.\(page.id.uuidString)", in: window, "⌄")
      _ = ctx.capture(window, "mini-window-already-open")

      // Another workspace picked in ⌄: the open page stays where it was; a copy goes there and shows.
      let list = try ctx.unwrap((window.windowController as? MiniWindowController)?.workspaceList, "the link's ⌄ list")
      await E2EInput.click(at: NSPoint(x: chevron.midX, y: chevron.midY), in: window)
      try await ctx.waitUntil("⌄ opens the list", timeout: 3) { list.phase == .shown }
      let listWindow = try ctx.unwrap(list.window, "list window")
      ctx.env.registerOwnWindow(listWindow)
      try await ctx.waitUntil("its field has the keyboard", timeout: 2) { listWindow.isKeyWindow && listWindow.firstResponder is NSTextView }
      await E2EInput.type(hereWS.displayTitle, in: listWindow)
      try await ctx.waitUntil("the workspace typed", timeout: 2) { list.session.query == hereWS.displayTitle }
      await E2EInput.press(.returnKey, in: listWindow)
      try await ctx.waitUntil("a copy shows in the picked workspace; the open page stays", timeout: 5) {
        page.workspace === rulesWS && !app.effects.miniWindows.isOpen(page) && app.currentWorkspace === hereWS
          && app.mainPaneTab.map { $0 !== page && $0.url == url && $0.workspace === hereWS } == true
      }
      ctx.expectEqual(rulesWS.tabs.filter { $0.url == url }.count, 1, "the open page still there, once")

      // Once more: still the open page; a new link then takes its mini-window's place.
      delegate.open(url)
      let again = try await site.preview(d, url, in: rulesWS)
      ctx.expect(again === page, "the open page again")

      // A link without a rule that redirects to the site: moved to the rule's workspace, one link mini-window still.
      let redirected = try site.url("/nav/a.html", "redirect")
      delegate.open(try ctx.fixture("/redirect", ["to": redirected.absoluteString]))
      _ = try await site.preview(d, redirected, in: rulesWS)
      ctx.expectEqual(app.effects.miniWindows.externalTabs.count, 1, "the new link took the open mini-window's place")
    }

    s.test("air traffic: previews set to Links without a rule: a rule's link opens straight in its workspace with Opened in · Change, which shows it in the mini-window with its list; a link without a rule still previews",
           timeout: 60, requires: shell) { ctx in
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let site = AirTraffic(ctx: ctx, app: app)
      let (rulesWS, _) = try await site.ruleWorkspace(d)
      app.library.saveLinkRule(LinkRule(text: AirTraffic.site, workspaceID: rulesWS.id))
      app.library.linkPreviewMode = .withoutRule

      let url = try site.url("/nav/b.html", "straight")
      delegate.open(url)
      try await ctx.waitUntil("the page is shown in the rule's workspace, no mini-window", timeout: 5) {
        guard let page = rulesWS.tabs.first(where: { $0.url == url }) else { return false }
        return app.currentWorkspace === rulesWS && !app.effects.miniWindows.isOpen(page)
      }
      let page = try ctx.unwrap(rulesWS.tabs.first { $0.url == url }, "the page")
      let toast = try ctx.unwrap(app.toasts.toasts.first { $0.title.hasPrefix("Opened in") }, "the Opened in toast")
      ctx.expectEqual(toast.action?.title, "Change", "with Change")
      toast.action?.perform()
      try await ctx.waitUntil("Change shows it in the mini-window with its workspace list", timeout: 5) {
        guard let window = d.e2eMiniWindow(tabID: page.id.uuidString) else { return false }
        ctx.env.registerOwnWindow(window)
        return (window.windowController as? MiniWindowController)?.state.showWorkspaceList == true
      }

      let plain = try ctx.fixture("/nav/c.html", ["via": "no-rule-\(site.tag)"])
      delegate.open(plain)
      _ = try await site.preview(d, plain, in: app.actions.ensureSharedWithMe())
    }

    s.test("air traffic: a click in a link's mini-window to a site with a rule moves the page to that rule's workspace (Keep follows), the mini-window stays; an archived workspace's rule is paused until it's back",
           timeout: 60, requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let site = AirTraffic(ctx: ctx, app: app)
      let (rulesWS, _) = try await site.ruleWorkspace(d)
      app.library.saveLinkRule(LinkRule(text: AirTraffic.site, workspaceID: rulesWS.id))
      let inbox = app.actions.ensureSharedWithMe()

      // A link without a rule, then a click on to the site.
      let plain = try ctx.fixture("/nav/a.html", ["via": "keep-\(site.tag)"])
      delegate.open(plain)
      let page = try await site.preview(d, plain, in: inbox)
      try await ctx.waitUntil("its first page loaded", timeout: 10) { page.liveState.loadState == .loaded(nil) }
      let onSite = try site.url("/nav/b.html", "clicked")
      let handle = try ctx.unwrap(d.e2eBrowser(tabID: page.id.uuidString), "page browser")
      let window = try ctx.unwrap(d.e2eMiniWindow(tabID: page.id.uuidString), "its mini-window")
      _ = try await ctx.js(handle, "document.getElementById('to-b').href = \(ctx.jsString(onSite.absoluteString))")
      window.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the mini-window is key", timeout: 3) { window.isKeyWindow }
      // A real click on the link (a script's navigation or a redirect wouldn't move the page).
      await E2EInput.click(at: try await ctx.windowPoint(for: "#to-b", handle: handle), in: window)
      try await ctx.waitUntil("Keep follows the site's rule: the page is in its workspace, still in the mini-window", timeout: 10) {
        page.url == onSite && page.workspace === rulesWS && app.effects.miniWindows.isOpen(page)
      }
      if let window = d.e2eMiniWindow(tabID: page.id.uuidString) { _ = ctx.capture(window, "mini-window-keep-follows") }

      // Archived: the rule is paused (Preferences says so), its links go where links without a rule go.
      app.actions.archiveWorkspace(rulesWS)
      env.modals.present(.accountPreferences(.pagesAndLinks))
      ctx.onCleanup { env.modals.dismiss() }
      _ = try await ctx.visibleControl("preferences.linkRules.paused.\(AirTraffic.site)", in: w, "the paused rule")
      _ = ctx.capture(w, "preferences-external-links-paused")
      env.modals.dismiss()
      let paused = try site.url("/nav/c.html", "paused")
      delegate.open(paused)
      _ = try await site.preview(d, paused, in: inbox)
      app.actions.unarchiveWorkspace(rulesWS)
      let back = try site.url("/nav/c.html", "back")
      delegate.open(back)
      _ = try await site.preview(d, back, in: rulesWS)
    }
  }
}

/// The tests' site: the fixtures under another name ("localhost"), so their own address (127.0.0.1) has no rule; a
/// workspace on a profile of its own for the rule, and everything put back afterwards (the preview mode, the rules).
@MainActor
private struct AirTraffic {
  static let site = "localhost"
  let ctx: E2EContext
  let app: AppState
  let tag = Int.random(in: 1000...9999)

  init(ctx: E2EContext, app: AppState) {
    self.ctx = ctx
    self.app = app
    let mode = app.library.linkPreviewMode
    let rules = app.library.linkRules
    app.library.linkPreviewMode = .always
    // A rule of the profile's for the site: taken out meanwhile.
    for rule in rules where rule.text == Self.site { app.library.removeLinkRule(id: rule.id) }
    ctx.onCleanup { [app] in
      for rule in app.library.linkRules where !rules.contains(rule) { app.library.removeLinkRule(id: rule.id) }
      for rule in rules where !app.library.linkRules.contains(where: { $0.id == rule.id }) { app.library.saveLinkRule(rule) }
      app.library.linkPreviewMode = mode
    }
  }

  func url(_ path: String, _ via: String) throws -> URL {
    var parts = try ctx.unwrap(URLComponents(url: try ctx.fixture(path, ["via": "\(via)-\(tag)"]), resolvingAgainstBaseURL: false), "fixture URL")
    parts.host = Self.site
    return try ctx.unwrap(parts.url, "the page at the site")
  }

  /// A workspace on a profile of its own, for the rule; deleted afterwards with its pages, its rules and the profile.
  func ruleWorkspace(_ d: any E2EShellDriving) async throws -> (Workspace, BrowserProfile) {
    let profile = app.actions.createProfile(name: "E2E Air Traffic \(tag)")
    let ws = app.actions.createWorkspace(title: "Air traffic \(tag)", icon: "✈️", profileID: profile.id, goTo: false)
    ctx.onCleanup { [app, ctx] in
      for tab in ws.tabs { if let window = d.e2eMiniWindow(tabID: tab.id.uuidString) { ctx.env.registerOwnWindow(window) } }
      if app.library.archivedWorkspaces.contains(ws) { app.actions.unarchiveWorkspace(ws) }
      await d.e2eDeleteWorkspace(id: ws.id.uuidString)
      app.actions.deleteProfile(profile.id)
    }
    return (ws, profile)
  }

  /// The link's page, in its link mini-window, in `workspace`.
  func preview(_ d: any E2EShellDriving, _ url: URL, in workspace: Workspace) async throws -> BrowserTab {
    try await ctx.waitUntil("the link's page is in a link mini-window, in \(workspace.displayTitle)", timeout: 10) {
      app.effects.miniWindows.externalTabs.contains { $0.url == url && $0.workspace === workspace }
    }
    let page = try ctx.unwrap(app.effects.miniWindows.externalTabs.first { $0.url == url }, "the link's page")
    if let window = d.e2eMiniWindow(tabID: page.id.uuidString) { ctx.env.registerOwnWindow(window) }
    // The rule's workspace goes with its pages; "Shared with me" stays.
    if workspace.isSharedWithMe { ctx.onCleanup { [app] in app.actions.removeTab(page, canUndo: false) } }
    return page
  }
}
