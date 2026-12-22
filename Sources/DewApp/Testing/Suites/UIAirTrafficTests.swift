#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Air Traffic: "always open in" rules typed in Settings › Pages & Links send links from other
/// apps to their workspace (in its profile, after a redirect too); a page already open there is shown, and stays there
/// when another workspace is picked (a copy goes); each link has a mini-window of its own; previews
/// skipped for rule links with a toast to change it; "Keep in" follows a click to a site with a rule; an archived
/// workspace's rules are paused.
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

      // Settings › Pages & Links: "localhost" typed in the new rule's field and Return: a rule for the workspace shown.
      // As the default browser: a test copy never is, and the rules are grayed and take no clicks then.
      DefaultBrowser.statusOverride = .dew
      ctx.onCleanup { DefaultBrowser.statusOverride = nil }
      env.modals.present(.accountPreferences(.pagesAndLinks))
      ctx.onCleanup { env.modals.dismiss() }
      try await site.openWaypoints(w)
      // Esc with the new rule's field focused closes Waypoints' sheet only: Settings stays, on Pages & Links.
      var field = try await ctx.visibleControl("preferences.linkRules.new.text", in: w, "the new rule's field")
      await E2EInput.click(at: NSPoint(x: field.midX, y: field.midY), in: w)
      try await ctx.waitUntil("typing goes to the field", timeout: 2) { w.firstResponder is NSTextView }
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc closed the sheet, not Settings", timeout: 3) {
        E2EViewFrames.frame("preferences.sheet", in: w) == nil && env.modals.modal == .accountPreferences(.pagesAndLinks)
      }
      try await site.openWaypoints(w)
      field = try await ctx.visibleControl("preferences.linkRules.new.text", in: w, "the new rule's field")
      await E2EInput.click(at: NSPoint(x: field.midX, y: field.midY), in: w)
      try await ctx.waitUntil("typing goes to the field", timeout: 2) { w.firstResponder is NSTextView }
      await E2EInput.type(AirTraffic.site, in: w)
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("the rule is saved and listed", timeout: 3) {
        app.library.linkRules.contains { $0.text == AirTraffic.site && $0.workspaceID == hereWS.id && $0.match == .contains }
          && E2EViewFrames.frame("preferences.linkRules.row.\(AirTraffic.site)", in: w) != nil
      }
      _ = ctx.capture(w, "preferences-external-links-rules")
      // An edit typed in a rule's field is kept when Esc closes Waypoints' sheet, then put back for the rest of the test.
      let ruleField = try await ctx.visibleControl("preferences.linkRules.text.\(AirTraffic.site)", in: w, "the rule's field")
      await E2EInput.click(at: NSPoint(x: ruleField.midX, y: ruleField.midY), in: w)
      await E2EInput.press("a", modifiers: .command, in: w)
      await E2EInput.type("\(AirTraffic.site)/kept", in: w)
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("the typed edit was kept", timeout: 3) { app.library.linkRules.contains { $0.text == "\(AirTraffic.site)/kept" } }
      if var edited = app.library.linkRules.first(where: { $0.text == "\(AirTraffic.site)/kept" }) {
        edited.text = AirTraffic.site
        app.library.updateLinkRule(edited)
      }
      // A click on Settings' dim, then one on the window's backdrop, each close only the sheet; Settings stays.
      try await site.openWaypoints(w)
      let dim = try ctx.unwrap(E2EViewFrames.frame("preferences.sheet.dim", in: w), "Settings' dim")
      await E2EInput.click(at: NSPoint(x: dim.minX + 30, y: dim.minY + 30), in: w)
      try await ctx.waitUntil("the dim click closed the sheet, not Settings", timeout: 3) {
        E2EViewFrames.frame("preferences.sheet", in: w) == nil && env.modals.modal == .accountPreferences(.pagesAndLinks)
      }
      try await site.openWaypoints(w)
      env.modals.clickOut(keyboardShortcut: false)
      try await ctx.waitUntil("the backdrop click closed the sheet, not Settings", timeout: 3) {
        E2EViewFrames.frame("preferences.sheet", in: w) == nil && env.modals.modal == .accountPreferences(.pagesAndLinks)
      }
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

      // Once more: still the open page; a new link then opens beside its mini-window.
      delegate.open(url)
      let again = try await site.preview(d, url, in: rulesWS)
      ctx.expect(again === page, "the open page again")

      // A link without a rule that redirects to the site: moved to the rule's workspace, in a mini-window of its own.
      let redirected = try site.url("/nav/a.html", "redirect")
      delegate.open(try ctx.fixture("/redirect", ["to": redirected.absoluteString]))
      _ = try await site.preview(d, redirected, in: rulesWS)
      ctx.expect(app.effects.miniWindows.isExternal(page), "the first link's mini-window is still open")
      ctx.expectEqual(app.effects.miniWindows.externalTabs.count, 2, "each link has a mini-window of its own")
    }

    s.test("air traffic: two links from other apps open two mini-windows, the second cascaded from the first on the same display; the first link again brings its own forward; closing one leaves the other; one after a resize leaves the resized one's header in sight",
           timeout: 60, requires: shell) { ctx in
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let site = AirTraffic(ctx: ctx, app: app)
      let inbox = app.actions.workspaceForLoosePages()
      let before = app.effects.miniWindows.externalTabs.count

      let first = try ctx.fixture("/nav/a.html", ["via": "first-\(site.tag)"])
      delegate.open(first)
      let a = try await site.preview(d, first, in: inbox)
      let second = try ctx.fixture("/nav/b.html", ["via": "second-\(site.tag)"])
      delegate.open(second)
      let b = try await site.preview(d, second, in: inbox)

      try await ctx.step("both open, each in its own window, the second not over the first") {
        ctx.expect(a !== b, "two pages")
        ctx.expect(app.effects.miniWindows.isExternal(a) && app.effects.miniWindows.isExternal(b), "both links' mini-windows are open")
        ctx.expectEqual(app.effects.miniWindows.externalTabs.count, before + 2, "a mini-window for each link")
        let wa = try ctx.unwrap(d.e2eMiniWindow(tabID: a.id.uuidString), "the first one's window")
        let wb = try ctx.unwrap(d.e2eMiniWindow(tabID: b.id.uuidString), "the second one's window")
        ctx.expect(wa !== wb, "two windows")
        let screen = try ctx.unwrap(wa.screen, "the first one's display")
        ctx.expect(MiniWindowRegistry.isOn(screen, wb.screen), "on the same display (the one in use)")
        // Its header (title, Keep in) stays in sight under the second: one step down the cascade, or anywhere else free.
        let topLeftA = NSPoint(x: wa.frame.minX, y: wa.frame.maxY), topLeftB = NSPoint(x: wb.frame.minX, y: wb.frame.maxY)
        ctx.expect(abs(topLeftA.x - topLeftB.x) >= 2 || abs(topLeftA.y - topLeftB.y) >= 2, "the second isn't right over the first",
                   "\(NSStringFromRect(wa.frame)) \(NSStringFromRect(wb.frame))")
        ctx.expect(screen.visibleFrame.contains(wb.frame), "the second is on the screen", NSStringFromRect(wb.frame))
        ctx.log("first \(NSStringFromRect(wa.frame)), second \(NSStringFromRect(wb.frame)), screen \(NSStringFromRect(screen.visibleFrame))")
        await ctx.sleep(0.3)
        ctx.capture(wb, "two-link-mini-windows")
      }

      try await ctx.step("the first link again: its own mini-window, no third, no copy") {
        delegate.open(first)
        ctx.expectEqual(app.effects.miniWindows.externalTabs.count, before + 2, "no new mini-window")
        ctx.expectEqual(inbox.tabs.filter { $0.url == first }.count, 1, "no copy of the page")
        ctx.expect(app.effects.miniWindows.isExternal(a) && !app.effects.miniWindows.showsAlreadyOpenPage(a), "still the link's own page")
      }

      try await ctx.step("closing the second leaves the first open; its page stays where its Keep said") {
        app.effects.closeMiniWindow(b)
        try await ctx.waitUntil("the second one's window closes", timeout: 3) { d.e2eMiniWindow(tabID: b.id.uuidString) == nil }
        ctx.expect(b.workspace === inbox && !b.liveState.pendingDeletion, "its page is kept in the workspace")
        ctx.expect(app.effects.miniWindows.isExternal(a), "the first one's mini-window is still open")
      }

      try await ctx.step("after the first is made bigger (the size new ones take), the next link leaves its header in sight") {
        let wa = try ctx.unwrap(d.e2eMiniWindow(tabID: a.id.uuidString), "the first one's window")
        let size = app.defaults.string(forKey: MiniWindowRegistry.sizeKey)
        ctx.onCleanup { app.defaults.set(size, forKey: MiniWindowRegistry.sizeKey) }
        // Bigger from its bottom right corner, its top left kept, as a drag of that corner does.
        let top = wa.frame.maxY
        wa.setFrame(NSRect(x: wa.frame.minX, y: top - 700, width: 700, height: 700), display: true)
        try await ctx.waitUntil("the size is kept for new ones", timeout: 2) {
          app.defaults.string(forKey: MiniWindowRegistry.sizeKey) == NSStringFromSize(NSSize(width: 700, height: 700))
        }
        let third = try ctx.fixture("/nav/c.html", ["via": "third-\(site.tag)"])
        delegate.open(third)
        let c = try await site.preview(d, third, in: inbox)
        let wc = try ctx.unwrap(d.e2eMiniWindow(tabID: c.id.uuidString), "the third one's window")
        let header = NSRect(x: wa.frame.minX, y: wa.frame.maxY - 44, width: wa.frame.width, height: 44)
        let covered = wc.frame.intersection(header)
        ctx.expect(covered.width <= 1 || covered.height <= 1, "the first one's header isn't under the third",
                   "first \(NSStringFromRect(wa.frame)), third \(NSStringFromRect(wc.frame))")
        ctx.log("first \(NSStringFromRect(wa.frame)), third \(NSStringFromRect(wc.frame))")
      }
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
      // The current workspace: the one the rule's link just brought in front.
      _ = try await site.preview(d, plain, in: rulesWS)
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
      let inbox = app.actions.workspaceForLoosePages()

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
      try await site.openWaypoints(w)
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

    s.test("air traffic: Waypoints' footer: Other links open in starts on Current workspace and lists no Agents; its mini-window row picks Never, which Pages & Links shows and links follow; an unmatched link lands in the workspace picked there; Current workspace sends it to the window's workspace, from Agent hub to the one used last",
           timeout: 60, requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let site = AirTraffic(ctx: ctx, app: app)
      let agents = try ctx.unwrap(app.library.workspaces.first(where: \.isAgents), "the Agents workspace (Dew's own)")
      let start = try ctx.unwrap(app.library.loosePagesWorkspace, "the workspace in front")
      // One that isn't in front, to pick for other links.
      let inbox = app.actions.createWorkspace(title: "Inbox \(site.tag)", icon: "📥", goTo: false)
      ctx.onCleanup { [ctx] in
        for tab in inbox.tabs { if let window = d.e2eMiniWindow(tabID: tab.id.uuidString) { ctx.env.registerOwnWindow(window) } }
        await d.e2eDeleteWorkspace(id: inbox.id.uuidString)
      }
      DefaultBrowser.statusOverride = .dew
      ctx.onCleanup { DefaultBrowser.statusOverride = nil }
      env.modals.present(.accountPreferences(.pagesAndLinks))
      ctx.onCleanup { env.modals.dismiss() }
      try await site.openWaypoints(w)

      let fallback = try await site.popUp("preferences.picker.Preferred workspace", in: w, "Other links open in")
      ctx.expectEqual(fallback.titleOfSelectedItem, WorkspaceSummary.currentWorkspaceLinkFallbackTitle, "links that match no waypoint: the current workspace")
      let fallbackTitles = site.titles(of: fallback)
      let inboxTitle = try ctx.unwrap(fallbackTitles.first { $0.hasPrefix("Inbox \(site.tag)") }, "a workspace of the person's in the menu")
      ctx.expect(!fallbackTitles.contains { $0.hasPrefix(Workspace.agentsTitle) },
                 "Agent hub is not offered in Other links open in", "\(fallbackTitles)")
      ctx.expectEqual(fallbackTitles.first, WorkspaceSummary.currentWorkspaceLinkFallbackTitle, "Current workspace comes first")
      if let lazy = fallback as? LazyPopUp { await UIPasswordAppCardSuites.captureOpenMenu(ctx, lazy, "waypoints-other-links-open") }
      let preview = try await site.popUp("preferences.picker.waypoints.previewMode", in: w, "the sheet's mini-window row")
      ctx.expectEqual(preview.titleOfSelectedItem, LinkPreviewMode.always.title, "every link previews, as set")
      _ = ctx.capture(w, "waypoints-footer")
      try site.pick(LinkPreviewMode.never.title, in: preview)
      try await ctx.waitUntil("Never is the setting", timeout: 3) { app.library.linkPreviewMode == .never }
      try await ctx.waitUntil("the sheet's row shows Never", timeout: 3) { preview.titleOfSelectedItem == LinkPreviewMode.never.title }
      await ctx.sleep(0.3)
      _ = ctx.capture(w, "waypoints-footer-never")
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc closed the sheet, not Settings", timeout: 3) {
        E2EViewFrames.frame("preferences.sheet", in: w) == nil && env.modals.modal == .accountPreferences(.pagesAndLinks)
      }
      let page = try await site.popUp("preferences.picker.Preview links in the mini-window first", in: w, "Pages & Links' mini-window row")
      try await ctx.waitUntil("Pages & Links shows Never too", timeout: 3) { page.titleOfSelectedItem == LinkPreviewMode.never.title }
      let link = try site.url("/nav/a.html", "never")
      let neverPlan = OpenInWorkspaceUseCase.externalLinkPlan(for: link, in: app.library)
      ctx.expect(neverPlan.closePopOut, "a link from another app skips the mini-window")
      ctx.expect(neverPlan.targetWorkspace === start, "unmatched link's plan targets the workspace in front")

      try await ctx.step("a workspace picked there: a link matching no waypoint lands in it") {
        try await site.openWaypoints(w)
        try site.pick(inboxTitle, in: try await site.popUp("preferences.picker.Preferred workspace", in: w, "Other links open in"))
        try await ctx.waitUntil("saved", timeout: 3) { app.library.defaultPagePreference.openInWorkspace?.workspaceID == inbox.id }
        env.modals.dismiss()
        app.library.linkPreviewMode = .always
        let unmatched = try ctx.fixture("/nav/a.html", ["via": "unmatched-\(site.tag)"])
        let plan = OpenInWorkspaceUseCase.externalLinkPlan(for: unmatched, in: app.library)
        ctx.expect(plan.rule == nil && plan.targetWorkspace === inbox && !plan.closePopOut,
                   "unmatched link plans for the picked workspace in a mini-window")
        delegate.open(unmatched)
        let landed = try await site.preview(d, unmatched, in: inbox)
        ctx.expect(landed.workspace === inbox && inbox.tabs.contains(landed), "the unmatched link landed in the picked workspace")
        ctx.expect(app.currentWorkspace === start, "the window stays where it was")
        if let mini = d.e2eMiniWindow(tabID: landed.id.uuidString) {
          await ctx.sleep(0.5)
          _ = ctx.capture(mini, "link-mini-window-picked-workspace")
        }
      }

      try await ctx.step("Current workspace: picked, still picked when the sheet opens again, and an unmatched link previews over the window's workspace") {
        let reading = app.actions.createWorkspace(title: "Reading \(site.tag)", icon: "📚", goTo: true)
        ctx.onCleanup { [app, ctx] in
          for tab in reading.tabs { if let window = d.e2eMiniWindow(tabID: tab.id.uuidString) { ctx.env.registerOwnWindow(window) } }
          if app.library.currentWorkspace === reading { app.actions.goToWorkspace(start, userInitiated: false) }
          await d.e2eDeleteWorkspace(id: reading.id.uuidString)
        }
        try await ctx.waitUntil("the window shows the new workspace", timeout: 3) { app.library.currentWorkspace === reading }
        env.modals.present(.accountPreferences(.pagesAndLinks))
        try await site.openWaypoints(w)
        let picker = try await site.popUp("preferences.picker.Preferred workspace", in: w, "Other links open in")
        try site.pick(WorkspaceSummary.currentWorkspaceLinkFallbackTitle, in: picker)
        try await ctx.waitUntil("saved", timeout: 3) { app.library.defaultPagePreference.openInWorkspace == .currentWorkspace }
        await ctx.sleep(0.3)
        _ = ctx.capture(w, "waypoints-footer-current-workspace")
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("the sheet closed", timeout: 3) { E2EViewFrames.frame("preferences.sheet", in: w) == nil }
        try await site.openWaypoints(w)
        let again = try await site.popUp("preferences.picker.Preferred workspace", in: w, "Other links open in, opened again")
        ctx.expectEqual(again.titleOfSelectedItem, WorkspaceSummary.currentWorkspaceLinkFallbackTitle, "shown as picked")
        env.modals.dismiss()

        let link = try ctx.fixture("/nav/b.html", ["via": "current-\(site.tag)"])
        let plan = OpenInWorkspaceUseCase.externalLinkPlan(for: link, in: app.library)
        ctx.expect(plan.rule == nil && plan.targetWorkspace === reading && !plan.closePopOut, "plans for the window's workspace, in a mini-window")
        delegate.open(link)
        let page = try await site.preview(d, link, in: reading)
        ctx.expect(reading.tabs.contains(page), "the link landed in the window's workspace")
        if let mini = d.e2eMiniWindow(tabID: page.id.uuidString) {
          await ctx.sleep(0.5)
          _ = ctx.capture(mini, "link-mini-window-current-workspace")
        }
        app.actions.goToWorkspace(agents, userInitiated: false)
        ctx.expect(OpenInWorkspaceUseCase.externalLinkPlan(for: link, in: app.library).targetWorkspace === reading,
                   "Agent hub in front: the person's workspace used last")
        app.actions.goToWorkspace(reading, userInitiated: false)

        // Two windows on two workspaces: the one made key last decides. Made key as a click does it
        // (`windowDidBecomeKey` → `BrowserWindows.activate`), behind the first window, so no foreground is needed.
        let windows = try ctx.unwrap(app.services.windows, "windows")
        let desk = app.actions.createWorkspace(title: "Desk \(site.tag)", icon: "🗂️", goTo: false)
        ctx.onCleanup { [ctx] in
          for tab in desk.tabs { if let window = d.e2eMiniWindow(tabID: tab.id.uuidString) { ctx.env.registerOwnWindow(window) } }
          await d.e2eDeleteWorkspace(id: desk.id.uuidString)
        }
        let second = windows.openWindow(showing: desk, frame: nil, makeKey: false)
        let w2 = try ctx.unwrap(second.window, "second window")
        ctx.env.registerOwnWindow(w2)
        ctx.onCleanup { [app] in
          if !second.isClosed { w2.close() }
          windows.activate(app)
        }
        windows.activate(second)
        try await ctx.waitUntil("the second window is the active one, on its workspace", timeout: 3) {
          windows.active === second && app.library.currentWorkspace === desk
        }
        let other = try ctx.fixture("/nav/c.html", ["via": "second-window-\(site.tag)"])
        ctx.expect(OpenInWorkspaceUseCase.externalLinkPlan(for: other, in: app.library).targetWorkspace === desk,
                   "plans for the second window's workspace")
        delegate.open(other)
        let otherPage = try await site.preview(d, other, in: desk)
        ctx.expect(desk.tabs.contains(otherPage) && !reading.tabs.contains(otherPage), "the link landed in the key window's workspace")
        windows.activate(app)
        try await ctx.waitUntil("the first window is active again", timeout: 3) {
          windows.active === app && app.library.currentWorkspace === reading
        }
        ctx.expect(OpenInWorkspaceUseCase.externalLinkPlan(for: other, in: app.library).targetWorkspace === reading,
                   "back on the first window: its workspace")
      }
    }

    s.test("air traffic: a new waypoint can't go to Agents; one saved before still shows Agents in its row",
           timeout: 60, requires: shell) { ctx in
      let (_, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let site = AirTraffic(ctx: ctx, app: app)
      let agents = try ctx.unwrap(app.library.workspaces.first(where: \.isAgents), "the Agents workspace")
      let own = app.actions.createWorkspace(title: "Moved here \(site.tag)", icon: "📥", goTo: false)
      ctx.onCleanup { app.actions.deleteWorkspace(own, undoable: false, userInitiated: false) }
      let agentsTitle = IconText.titleWithIcon(try ctx.unwrap(env.context.workspaces.first { $0.id == agents.id }, "Agents' summary"))
      // Links reach Dew, so the sheet isn't grayed out and its fields take typing.
      DefaultBrowser.statusOverride = .dew
      ctx.onCleanup { DefaultBrowser.statusOverride = nil }
      // A rule from before: its row keeps Agents so it says where its links go.
      app.library.saveLinkRule(LinkRule(text: AirTraffic.site, workspaceID: agents.id))
      env.modals.present(.accountPreferences(.pagesAndLinks))
      ctx.onCleanup { env.modals.dismiss() }
      try await site.openWaypoints(w)

      let new = try await site.popUp("preferences.linkRules.new.workspace", in: w, "the new waypoint's workspace menu")
      let offered = site.titles(of: new)
      ctx.expect(!offered.contains(agentsTitle), "a new waypoint isn't offered Agent hub", "\(offered)")
      ctx.expect(offered.contains { $0.hasPrefix("Moved here \(site.tag)") }, "a workspace of the person's is", "\(offered)")
      let old = try await site.popUp("preferences.linkRules.workspace.\(AirTraffic.site)", in: w, "the saved rule's workspace menu")
      ctx.expectEqual(old.titleOfSelectedItem, agentsTitle, "the rule from before shows Agents")
      _ = ctx.capture(w, "waypoints-no-agents")
      // Moved off Agents while new text is typed in it: both stick (the row made again keeps neither the old place nor text).
      let ruleField = try await ctx.visibleControl("preferences.linkRules.text.\(AirTraffic.site)", in: w, "the rule's field")
      await E2EInput.click(at: NSPoint(x: ruleField.midX, y: ruleField.midY), in: w)
      try await ctx.waitUntil("typing goes to the field", timeout: 2) { w.firstResponder is NSTextView }
      // Select All in the field, what ⌘A does there: while Dew isn't the active app (background runs), a posted ⌘A reaches
      // no menu.
      (w.firstResponder as? NSTextView)?.selectAll(nil)
      await E2EInput.type("\(AirTraffic.site)/moved", in: w)
      let ownTitle = try ctx.unwrap(site.titles(of: old).first { $0.hasPrefix("Moved here \(site.tag)") }, "the workspace in the rule's menu")
      try site.pick(ownTitle, in: old)
      try await ctx.waitUntil("the rule went to that workspace", timeout: 3) {
        app.library.linkRules.contains { $0.text.hasPrefix(AirTraffic.site) && $0.workspaceID == own.id }
      }
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("its typed text was kept, still in that workspace", timeout: 3) {
        app.library.linkRules.contains { $0.text == "\(AirTraffic.site)/moved" && $0.workspaceID == own.id }
      }
      ctx.expect(!app.library.linkRules.contains { $0.text.hasPrefix(AirTraffic.site) && $0.workspaceID == agents.id }, "nothing went back to Agents",
                 "\(app.library.linkRules.map { "\($0.text) → \($0.workspaceID)" })")
    }

    s.test("air traffic: a link's mini-window: Open in a workspace on another profile opens the page again there at once and says so; Undo puts it back in the profile it came from",
           timeout: 60, requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let site = AirTraffic(ctx: ctx, app: app)
      let (other, profile) = try await site.ruleWorkspace(d)
      if let front = app.currentWorkspace { ctx.onCleanup { [app] in app.actions.goToWorkspace(front) } }
      let start = app.actions.workspaceForLoosePages()
      let url = try site.url("/nav/a.html", "reopen")
      delegate.open(url)
      let page = try await site.preview(d, url, in: start)
      let home = app.runtime.expectedProfile(for: page)
      try await ctx.waitUntil("the page loaded in its workspace's profile", timeout: 10) {
        app.runtime.browser(for: page)?.profile == home && page.liveState.loadState == .loaded(nil)
      }
      let first = try ctx.unwrap(app.runtime.browser(for: page), "the page's browser")
      let cookie = "e2ereopen\(site.tag)"
      _ = try await first.evaluateJavaScript("document.cookie = '\(cookie)=1; path=/'; true")
      ctx.onCleanup { await app.engine.deleteWebsiteData(sites: [AirTraffic.site], profile: home) }

      // Open in › the workspace on the other profile: a new browser there, at once, without its cookies.
      app.effects.openInWorkspace(page, other, remember: false)
      try await ctx.waitUntil("moved, in a new browser in the workspace's profile, loaded", timeout: 10) {
        page.workspace === other && app.runtime.browser(for: page).map { $0 !== first && $0.profile == profile.engineProfile } == true
          && page.liveState.loadState == .loaded(nil)
      }
      let moved = try ctx.unwrap(app.runtime.browser(for: page), "the page's new browser")
      let cookies = try await moved.evaluateJavaScript("document.cookie") ?? ""
      ctx.expect(!cookies.contains(cookie), "signed in as the new profile, not the old one", cookies)
      let toast = try ctx.unwrap(app.toasts.toasts.last { $0.title.hasPrefix("Page moved to") }, "the move's toast")
      ctx.expectEqual(toast.text, "Opened again in \(profile.name)", "the toast says it opened again")
      app.toasts.update(id: toast.id) { $0.sticky = true }
      try await ctx.waitUntil("the toast is on screen", timeout: 3) { E2EViewFrames.frame("toast.\(toast.id)", in: w) != nil }
      await ctx.sleep(0.4)   // its slide in settles
      _ = ctx.capture(w, "open-in-other-profile-toast")

      // Its Undo: back in the workspace it came from, in a new browser in the profile it came from, its cookies there.
      try ctx.unwrap(toast.action, "the toast's Undo").perform()
      app.toasts.dismiss(id: toast.id)
      try await ctx.waitUntil("back where it was, in its old profile, loaded", timeout: 10) {
        page.workspace === start && app.runtime.browser(for: page).map { $0 !== moved && $0.profile == home } == true
          && page.liveState.loadState == .loaded(nil)
      }
      let back = try await ctx.unwrap(app.runtime.browser(for: page), "the page's browser after Undo").evaluateJavaScript("document.cookie") ?? ""
      ctx.expect(back.contains(cookie), "signed in as the old profile again", back)
    }

    s.test("air traffic: a link's mini-window: Remember on, Agents still takes the page but saves no waypoint",
           timeout: 60, requires: shell) { ctx in
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let site = AirTraffic(ctx: ctx, app: app)
      let agents = try ctx.unwrap(app.library.workspaces.first(where: \.isAgents), "the Agents workspace")
      if let front = app.currentWorkspace { ctx.onCleanup { [app] in app.actions.goToWorkspace(front) } }
      let url = try site.url("/nav/a.html", "agents")
      delegate.open(url)
      let page = try await site.preview(d, url, in: app.actions.workspaceForLoosePages())
      app.effects.openInWorkspace(page, agents, remember: true)
      try await ctx.waitUntil("the page went to Agents", timeout: 5) { page.workspace === agents }
      ctx.expect(!app.library.linkRules.contains { $0.text == AirTraffic.site }, "no waypoint to Agents was saved",
                 "\(app.library.linkRules.map(\.text))")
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

  /// Settings › Pages & Links: Waypoints' button, which opens the rules in a sheet over Settings.
  func openWaypoints(_ w: NSWindow) async throws {
    let button = try await ctx.visibleControl("preferences.button.linkRules.manage", in: w, "Waypoints' Set waypoints button")
    await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
    try await ctx.waitUntil("Waypoints' sheet is up", timeout: 3) { E2EViewFrames.frame("preferences.sheet", in: w) != nil }
  }

  /// A Settings picker (an `NSPopUpButton`) at its marked frame.
  func popUp(_ id: String, in w: NSWindow, _ what: String) async throws -> NSPopUpButton {
    let frame = try await ctx.visibleControl(id, in: w, what)
    let point = NSPoint(x: frame.midX, y: frame.midY)
    // The pop-up the tag is on: its frame is the tagged one, so Pages & Links' pop-up under the sheet, at that point
    // too, is never taken for the sheet's.
    func gap(_ popUp: NSPopUpButton) -> CGFloat {
      let f = popUp.convert(popUp.bounds, to: nil)
      return abs(f.minX - frame.minX) + abs(f.minY - frame.minY) + abs(f.width - frame.width) + abs(f.height - frame.height)
    }
    func find(_ view: NSView) -> NSPopUpButton? {
      var best: NSPopUpButton?
      func walk(_ v: NSView) {
        if let p = v as? NSPopUpButton, !p.isHiddenOrHasHiddenAncestor, p.convert(p.bounds, to: nil).contains(point),
           best.map({ gap(p) < gap($0) }) ?? true { best = p }
        v.subviews.forEach(walk)
      }
      walk(view)
      return best.flatMap { gap($0) < 4 ? $0 : nil }
    }
    // From the tagged view (the pop-up itself) up to the nearest ancestor holding it.
    var near = E2EViewFrames.tagged(id, in: w)?.view
    while let view = near {
      if let found = find(view) { return found }
      near = view.superview
    }
    var popUps: [String] = []
    func list(_ view: NSView) {
      if let p = view as? NSPopUpButton { popUps.append("\(type(of: p)) \(p.convert(p.bounds, to: nil)) \(p.titleOfSelectedItem ?? "-")") }
      view.subviews.forEach(list)
    }
    if let root = w.contentView?.superview ?? w.contentView { list(root) }
    throw E2EFailure(description: "\(what): no pop-up button at \(point) (tagged \(frame)); pop-ups in the window: \(popUps)")
  }

  /// Picks `title` as a person would: the menu filled as it opens (it holds the chosen item until then), then the item.
  func pick(_ title: String, in popUp: NSPopUpButton) throws {
    _ = titles(of: popUp)
    let index = popUp.indexOfItem(withTitle: title)
    guard index >= 0 else { throw E2EFailure(description: "no \(title) in \(popUp.itemTitles)") }
    popUp.selectItem(at: index)
    _ = popUp.sendAction(popUp.action, to: popUp.target)
  }

  /// What the menu offers once it opens (it holds only the chosen item until then).
  func titles(of popUp: NSPopUpButton) -> [String] {
    if let menu = popUp.menu { menu.delegate?.menuNeedsUpdate?(menu) }
    return popUp.itemTitles
  }

  init(ctx: E2EContext, app: AppState) {
    self.ctx = ctx
    self.app = app
    let mode = app.library.linkPreviewMode
    let openIn = app.library.defaultPagePreference.openInWorkspace
    let rules = app.library.linkRules
    app.library.linkPreviewMode = .always
    app.library.defaultPagePreference.openInWorkspace = .currentWorkspace
    // A rule of the profile's for the site: taken out meanwhile.
    for rule in rules where rule.text == Self.site { app.library.removeLinkRule(id: rule.id) }
    ctx.onCleanup { [app] in
      for rule in app.library.linkRules where !rules.contains(rule) { app.library.removeLinkRule(id: rule.id) }
      for rule in rules where !app.library.linkRules.contains(where: { $0.id == rule.id }) { app.library.saveLinkRule(rule) }
      app.library.linkPreviewMode = mode
      app.library.defaultPagePreference.openInWorkspace = openIn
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
    // A workspace the test made goes with its pages; one that was there before keeps none of them.
    ctx.onCleanup { [app] in if page.workspace != nil, !page.liveState.pendingDeletion { app.actions.removeTab(page, canUndo: false) } }
    return page
  }
}
