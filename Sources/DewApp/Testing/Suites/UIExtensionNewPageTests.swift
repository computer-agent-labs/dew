#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// Extensions on New Page: one used there gets a blank tab behind the page (its popup, its action, its side panel), and a
/// new tab one opens, or a page it sends to New Tab, shows New Page over the extension's own tab. What's typed loads in
/// that tab, the page stays in the sidebar until it's closed, and Esc in the popup closes only the popup.
extension UISuites {
  func addExtensionNewPageTests(_ s: E2ESuite) {
    s.test("extensions on new page: a click gives the page a tab the popup sees and a typed address loads in; an action with no popup and a side panel run too",
           timeout: 120, requires: [.shellDriver, .commandDriver, .fixtures, .realEngine]) { ctx in
      let rig = try await ExtensionNewPageRig(ctx, "Click")
      let page = try await rig.newPage()
      ctx.expect(rig.browser(page) == nil, "no tab behind New Page before the click")
      ctx.capture(rig.window, "new page")
      let popup = try await rig.openPopup()
      let behind = try ctx.unwrap(rig.browser(page), "the tab behind New Page")
      E2EWindowHelpers.captureWithPopovers(ctx, rig.window, "popup on new page")
      ctx.expect(page.isNewPage && rig.workspace.primaryTab === page, "New Page still shows")
      let sees = await rig.ask(popup, "chrome.tabs.query({active: true, currentWindow: true}).then(\(ExtensionNewPageRig.brief))")
      ctx.expectEqual(sees[0]["url"].string, "", "the popup's current tab is a blank one")
      ctx.expect(sees[0]["id"].int ?? -1 > 0, "with an id", sees.brief())

      // The popup sends its tab to a site: New Page turns into it, the same tab, with no step Back.
      let site = try ctx.fixture("/tab", ["n": "sent-on"])
      _ = await rig.ask(popup, "chrome.tabs.update(\(sees[0]["id"].int ?? -1), {url: '\(site.absoluteString)'}).then(() => 1)")
      try await ctx.waitUntil("New Page became the site", timeout: 10) { page.url == site && !behind.state.isLoading }
      ctx.expect(rig.browser(page) === behind, "in the same tab")
      ctx.expect(!rig.app.runtime.canGoBack(page), "nothing to go back to")
      ctx.expect(!page.liveState.keptForExtension, "an ordinary page now")
      rig.system.closePopup()

      // No popup: the action's click reaches the extension with the tab. A typed address loads in it.
      _ = await rig.ask(rig.controller, "chrome.storage.local.remove('clicked').then(() => chrome.action.setPopup({popup: ''})).then(() => 1)")
      let second = try await rig.newPage()
      rig.system.togglePopup(rig.id)
      var clicked = JSONValue.null
      for _ in 0..<20 where clicked["id"].int == nil {
        clicked = await rig.ask(rig.controller, "chrome.storage.local.get('clicked').then(v => v.clicked || {})")
        await ctx.sleep(0.1)
      }
      ctx.expect(clicked["id"].int ?? -1 > 0, "the action ran, with a tab", clicked.brief())
      let held = try ctx.unwrap(rig.browser(second), "its tab")
      let typed = try ctx.fixture("/tab", ["n": "typed"])
      rig.app.navigate(tabID: second.id, to: typed)
      try await ctx.waitUntil("the typed address shows", timeout: 10) { held.state.documentURL == typed && !held.state.isLoading }
      ctx.expect(rig.browser(second) === held && second.url == typed, "in the tab the extension was used on")
      ctx.expectEqual(try await ctx.js(held, "document.visibilityState").string, "visible", "on screen")

      // Its side panel, over a third.
      _ = await rig.ask(rig.controller, "chrome.sidePanel.setPanelBehavior({openPanelOnActionClick: true}).then(() => 1)")
      let third = try await rig.newPage()
      rig.system.togglePopup(rig.id)
      try await ctx.waitUntil("the side panel opened", timeout: 8) { rig.system.sidePanels.shownSession(rig.id)?.handle.state.isLoading == false }
      ctx.expect(third.isNewPage && rig.browser(third) != nil, "beside New Page, with its tab")
      await ctx.sleep(0.5)
      ctx.capture(rig.window, "side panel on new page")
      ctx.expect(rig.app.toasts.visibleToasts.isEmpty, "no toast", "\(rig.app.toasts.visibleToasts.map(\.title))")
    }

    s.test("extensions on new page: new tabs an extension opens and a site it sends to New Tab show New Page; about:blank by name stays",
           timeout: 150, requires: [.shellDriver, .commandDriver, .fixtures, .realEngine]) { ctx in
      let rig = try await ExtensionNewPageRig(ctx, "New tabs")
      let b = rig.controller
      let one = "t => ({id: t.id, url: t.url, pending: t.pendingUrl, active: t.active})"
      let typed = try ctx.fixture("/tab", ["n": "typed"]), site = try ctx.fixture("/tab", ["n": "site"])
      // (windows.create first: with another tab an extension opened still there, Chromium asks for that one in front again.)
      for (name, call) in [("windows.create({})", "chrome.windows.create({}).then(w => (\(one))(w.tabs[0]))"),
                           ("tabs.create({})", "chrome.tabs.create({}).then(\(one))"),
                           ("chrome://newtab", "chrome.tabs.create({url: 'chrome://newtab'}).then(\(one))")] {
        await rig.showOwnPage()
        let (page, answer) = try await rig.opened(by: call, name)
        let tab = try ctx.unwrap(rig.browser(page), "\(name): its tab")
        try await ctx.waitUntil("\(name): New Page", timeout: 5) { page.isNewPage }
        ctx.expect(rig.workspace.primaryTab === page, "\(name): in front")
        ctx.expectEqual(page.title ?? "", "", "\(name): no title of its own")
        ctx.expect(page.liveState.keptForExtension, "\(name): kept")
        await ctx.sleep(0.5)
        ctx.expect(page.isNewPage && page.url == BrowserTab.newPageURL, "\(name): still New Page once its tab settled", page.url?.absoluteString ?? "")
        ctx.capture(rig.window, "opened by \(name)")
        if name == "windows.create({})" {
          rig.app.actions.removeTab(page, canUndo: false)
        } else if name == "chrome://newtab" {
          _ = await rig.ask(b, "chrome.tabs.update(\(answer["id"].int ?? -1), {url: '\(site.absoluteString)'}).then(() => 1)")
          try await ctx.waitUntil("sent on: New Page became the site", timeout: 10) { page.url == site && !tab.state.isLoading }
          // And back to New Tab: nothing of the site stays in its row, and Back returns to it.
          _ = await rig.ask(b, "chrome.tabs.update(\(answer["id"].int ?? -1), {url: 'chrome://newtab'}).then(() => 1)")
          try await ctx.waitUntil("sent to New Tab: New Page", timeout: 10) { page.isNewPage }
          await ctx.sleep(0.8)
          ctx.capture(rig.window, "site sent to new tab")
          ctx.expect(page.isNewPage && page.title == nil && page.faviconURL == nil && page.liveState.faviconImage == nil, "nothing of the site",
                     "title \(page.title ?? "none") icon \(page.faviconURL != nil)")
          ctx.expect(rig.browser(page) === tab && rig.app.runtime.canGoBack(page), "the same tab, with a step Back")
          rig.app.runtime.goBack(page)
          try await ctx.waitUntil("Back: the site", timeout: 10) { page.url == site && !tab.state.isLoading }
          ctx.expect(page.title?.isEmpty == false, "with its title")
          rig.app.runtime.goForward(page)
          try await ctx.waitUntil("Forward: New Page", timeout: 10) { page.isNewPage }
        } else {
          rig.app.navigate(tabID: page.id, to: typed)
          try await ctx.waitUntil("typed: the page", timeout: 10) { tab.state.documentURL == typed && !tab.state.isLoading }
          ctx.expect(rig.browser(page) === tab && page.url == typed, "in the extension's own tab")
          let now = await rig.ask(b, "chrome.tabs.get(\(answer["id"].int ?? -1)).then(\(one))")
          ctx.expectEqual(now["url"].string, typed.absoluteString, "which the extension follows")
        }
      }
      // One by name, in front or sent there, stays a blank page.
      await rig.showOwnPage()
      let (blank, _) = try await rig.opened(by: "chrome.tabs.create({url: 'about:blank'}).then(\(one))", "about:blank")
      await ctx.sleep(0.5)
      ctx.expectEqual(blank.url?.absoluteString, "about:blank", "asked for by name")
      // A pinned page sent to New Tab stays the blank page it was.
      await rig.showOwnPage()
      let (pinned, answer) = try await rig.opened(by: "chrome.tabs.create({url: '\(site.absoluteString)'}).then(\(one))", "a page to pin")
      try await ctx.waitUntil("loaded", timeout: 10) { pinned.url == site && pinned.liveState.hasCompletedLoad }
      rig.app.actions.togglePin(pinned, notify: false)
      _ = await rig.ask(b, "chrome.tabs.update(\(answer["id"].int ?? -1), {url: 'chrome://newtab'}).then(() => 1)")
      try await ctx.waitUntil("sent there", timeout: 10) { rig.browser(pinned)?.state.url?.absoluteString == "about:blank" }
      ctx.expect(!pinned.isNewPage && pinned.pinned, "a pinned page stays as it was")
      rig.app.actions.togglePin(pinned, notify: false)
    }

    s.test("extensions on new page: a page an extension opened and duplicates is copied beside it, a New Page as a New Page; about:blank by name stays",
           timeout: 120, requires: [.shellDriver, .commandDriver, .fixtures, .realEngine, .captures]) { ctx in
      guard UISuites.hasEngineExport("dew_page_copied_from_v1") else { try ctx.envBlocked("engine without patch 0019's update (a duplicated page is a page)") }
      let rig = try await ExtensionNewPageRig(ctx, "Copies")
      let b = rig.controller, ws = rig.workspace
      let site = try ctx.fixture("/tab", ["n": "site"]), blank = try ctx.unwrap(URL(string: "about:blank"), "about:blank")
      for (name, call, url) in [("a site", "chrome.tabs.create({url: '\(site.absoluteString)'})", site),
                                ("New Page", "chrome.tabs.create({})", BrowserTab.newPageURL),
                                ("about:blank by name", "chrome.tabs.create({url: 'about:blank'})", blank)] {
        await rig.showOwnPage()
        let (page, answer) = try await rig.opened(by: call + ".then(t => ({id: t.id}))", name)
        try await ctx.waitUntil("\(name): the page", timeout: 10) { page.url == url && rig.browser(page)?.state.isLoading == false }
        if !page.isNewPage { await rig.expectDraws(page, "\(name): the original, before its copy") }
        // Another page opened since, in front: the copy still goes beside its original.
        await rig.showOwnPage()
        let (newer, _) = try await rig.opened(by: "chrome.tabs.create({url: '\(site.absoluteString)'}).then(t => ({id: t.id}))", "\(name): a newer page")
        let before = Set(ws.tabs.map(\.id))
        let copied = await rig.ask(b, "chrome.tabs.duplicate(\(answer["id"].int ?? -1)).then(async t => ({id: t && t.id, window: t && t.windowId, original: (await chrome.tabs.get(\(answer["id"].int ?? -1))).windowId}))")
        try await ctx.waitUntil("\(name): a page more", timeout: 10) { ws.tabs.count == before.count + 1 }
        let copy = try ctx.unwrap(ws.tabs.first { !before.contains($0.id) }, "\(name): the copy")
        try await ctx.waitUntil("\(name): the copy's page", timeout: 10) { copy.url == url && rig.browser(copy)?.state.isLoading == false }
        await ctx.sleep(0.5)
        ctx.expectEqual(copy.url, url, "\(name): the copy once it settled")
        ctx.expect(ws.primaryTab === copy, "\(name): in front")
        ctx.expectEqual(ws.tabs.firstIndex(of: copy), ws.tabs.firstIndex(of: page).map { $0 + 1 }, "\(name): right after its original")
        ctx.capture(rig.window, "copy of \(name)")
        ctx.expect(copied["window"].int != nil && copied["window"] != copied["original"], "\(name): in a window of its own", copied.brief())
        if copy.isNewPage {
          ctx.expect(copy.liveState.keptForExtension, "\(name): kept")
          _ = await rig.ask(b, "chrome.tabs.update(\(copied["id"].int ?? -1), {url: '\(site.absoluteString)'}).then(() => 1)")
          try await ctx.waitUntil("\(name): the copy goes where it's sent", timeout: 10) { copy.url == site }
          ctx.expect(page.isNewPage, "\(name): its original stays")
          _ = await rig.ask(b, "chrome.tabs.update(\(answer["id"].int ?? -1), {url: '\(site.absoluteString)'}).then(() => 1)")
          try await ctx.waitUntil("\(name): so does its original", timeout: 10) { page.url == site && rig.browser(page)?.state.isLoading == false }
        }
        // Each still draws: with the other open, and the original once the copy is closed.
        await rig.expectDraws(copy, "\(name): the copy")
        await rig.expectDraws(page, "\(name): the original, beside its copy")
        await rig.expectDraws(copy, "\(name): the copy, shown again")
        rig.app.actions.removeTab(copy, canUndo: false)
        await ctx.sleep(1)
        await rig.expectDraws(page, "\(name): the original, its copy closed")
        for tab in [newer, page] { rig.app.actions.removeTab(tab, canUndo: false) }
      }
    }

    s.test("extensions on new page: an empty tab opened in the background stays there and is New Page from the first look", timeout: 90,
           requires: [.shellDriver, .commandDriver, .fixtures, .realEngine]) { ctx in
      guard DewEngineBootstrap.keepsExtensionTabsBehind else { try ctx.envBlocked("engine without Chromium patch 0060's update (extension tabs behind)") }
      let rig = try await ExtensionNewPageRig(ctx, "Behind")
      await rig.showOwnPage()
      let own = rig.workspace.primaryTab
      let (page, answer) = try await rig.opened(by: "chrome.tabs.create({active: false}).then(t => ({id: t.id, active: t.active}))", "active: false")
      ctx.expectEqual(answer["active"].bool, false, "the extension is told so")
      try await ctx.waitUntil("New Page, behind", timeout: 5) { page.isNewPage }
      await ctx.sleep(0.5)
      ctx.expect(rig.workspace.primaryTab === own && page.liveState.keptForExtension, "the page in front stays")
      ctx.expect(!rig.env.isEmbeddedNewPageSearch(rig.env.modals.modal), "no search opened for it")
      rig.app.actions.goToTab(page)
      ctx.expect(rig.workspace.primaryTab === page && page.isNewPage, "gone to: New Page at once")
      let typed = try ctx.fixture("/tab", ["n": "behind"]), tab = try ctx.unwrap(rig.browser(page), "its tab")
      await ctx.sleep(0.5)
      ctx.expect(page.isNewPage, "and still")
      rig.app.navigate(tabID: page.id, to: typed)
      try await ctx.waitUntil("typed: the page", timeout: 10) { tab.state.documentURL == typed && !tab.state.isLoading }
      ctx.expect(rig.browser(page) === tab, "in the extension's own tab")
    }

    s.test("extensions on new page: the page stays when it's left, freed for memory and closed then undone; ⌘T makes another and Ask Dew takes its tab away",
           timeout: 150, requires: [.shellDriver, .commandDriver, .fixtures, .realEngine]) { ctx in
      let rig = try await ExtensionNewPageRig(ctx, "Kept")
      let (app, ws) = (rig.app, rig.workspace)
      let kept = try await rig.newPage()
      _ = try await rig.openPopup()
      rig.system.closePopup()
      let other = try await rig.newPage()
      ctx.expect(other !== kept && ws.tabs.contains(kept), "⌘T made another")
      await rig.showOwnPage()
      await ctx.sleep(0.5)
      ctx.expect(ws.tabs.contains(kept) && !ws.tabs.contains(other), "left: the extension's stays, the unused one went")
      ctx.capture(rig.window, "kept new page in the sidebar")

      // Freed as the memory passes free a page: a New Page still, and an extension used on it again has a tab.
      ctx.expect(app.runtime.freeHiddenPage(kept), "freed while hidden")
      let freed = try ctx.unwrap(rig.browser(kept), "its tab, freed in place")
      ctx.expect(kept.liveState.isDiscarded && freed.state.isDiscarded, "freed in place")
      ctx.expect(kept.isNewPage && ws.tabs.contains(kept), "still a New Page")
      await rig.d.e2eSelectTab(id: kept.id.uuidString)
      try await ctx.waitUntil("shown again", timeout: 5) { ws.primaryTab === kept }
      await ctx.sleep(1)
      ctx.log("shown again: discarded \(freed.state.isDiscarded), at \(freed.state.documentURL?.absoluteString ?? "nothing"), New Tab's \(freed.state.showsNewTabPage)")
      ctx.expect(kept.isNewPage && kept.liveState.keptForExtension && rig.browser(kept) === freed, "shown again: a New Page still, over the same tab")
      // (What a page whose renderer was ended for memory gets when it's shown.)
      freed.reload(ignoringCache: false)
      await ctx.sleep(1)
      ctx.expect(kept.isNewPage && kept.liveState.keptForExtension, "reloaded: a New Page still")
      _ = try await rig.openPopup()
      ctx.expect(kept.isNewPage && rig.browser(kept) === freed, "used again: a New Page still, over the same tab")
      let sees = await rig.ask(rig.system.popup!.handle!, "chrome.tabs.query({active: true, currentWindow: true}).then(\(ExtensionNewPageRig.brief))")
      ctx.expect(sees[0]["id"].int ?? -1 > 0, "the popup has a tab again", sees.brief())
      // It still takes an address, and with New Tab in its history, freed again, it comes back as New Page too.
      let tabID = sees[0]["id"].int ?? -1, site = try ctx.fixture("/tab", ["n": "after-freeing"])
      rig.system.closePopup()
      _ = await rig.ask(rig.controller, "chrome.tabs.update(\(tabID), {url: '\(site.absoluteString)'}).then(() => 1)")
      try await ctx.waitUntil("the freed tab takes an address", timeout: 10) { kept.url == site && !freed.state.isLoading && !freed.state.isDiscarded }
      _ = await rig.ask(rig.controller, "chrome.tabs.update(\(tabID), {url: 'chrome://newtab'}).then(() => 1)")
      try await ctx.waitUntil("sent to New Tab", timeout: 10) { kept.isNewPage && !freed.state.isLoading }
      await rig.showOwnPage()
      await ctx.sleep(0.5)
      ctx.expect(app.runtime.freeHiddenPage(kept) && freed.state.isDiscarded, "freed again, at New Tab")
      await rig.d.e2eSelectTab(id: kept.id.uuidString)
      try await ctx.waitUntil("its document is back", timeout: 5) { ws.primaryTab === kept && !freed.state.isDiscarded }
      await ctx.sleep(1)
      ctx.expect(kept.isNewPage && kept.liveState.keptForExtension && rig.browser(kept) === freed, "a New Page still, over the same tab",
                 "at \(freed.state.documentURL?.absoluteString ?? "nothing"), New Tab's \(freed.state.showsNewTabPage)")

      // Closed and undone: back as a New Page that stays.
      app.actions.removeTab(kept)
      try await ctx.waitUntil("closed", timeout: 5) { !ws.tabs.contains(kept) || kept.liveState.pendingDeletion }
      rig.env.run(.undoLastAction)
      try await ctx.waitUntil("Undo brings it back", timeout: 5) { ws.tabs.contains { $0.isNewPage && !$0.liveState.pendingDeletion } }
      let back = try ctx.unwrap(ws.tabs.first { $0.isNewPage && !$0.liveState.pendingDeletion }, "the page Undo brought back")
      ctx.expect(back.isFreshNewPage, "a New Page")
      ctx.log("undone: same page \(back === kept), kept \(back.liveState.keptForExtension), browser \(rig.browser(back) != nil)")

      // Ask Dew on one: the chat takes its place, and the extension's tab is gone.
      let asked = try await rig.newPage()
      _ = try await rig.openPopup()
      rig.system.closePopup()
      let tab = try ctx.unwrap(rig.browser(asked), "its tab")
      let id = await rig.ask(rig.controller, "chrome.tabs.query({}).then(ts => ts.length)")
      let thread = AgentThread(title: "Asked", sourceWorkspaceID: ws.id, sourceProfileID: BrowserProfile.personalID, surface: .panel)
      app.actions.openAgentThread(thread)
      ctx.expect(app.actions.openChatInMain(thread.id), "the chat opened")
      ctx.expect(DewPage.agentThreadID(asked.url) == thread.id && !asked.liveState.keptForExtension, "in the New Page's place")
      try await ctx.waitUntil("the extension's tab closed", timeout: 5) { rig.browser(asked) == nil }
      let after = await rig.ask(rig.controller, "chrome.tabs.query({}).then(ts => ts.length)")
      ctx.log("tabs the extension counts: \(id.brief()) then \(after.brief()); closed \(tab.id.rawValue)")
      app.actions.removeTab(asked, canUndo: false)
    }

    s.test("extensions on new page: Side, a private workspace and one with its own profile give the tab that page's profile",
           timeout: 150, requires: [.shellDriver, .commandDriver, .fixtures, .realEngine]) { ctx in
      let rig = try await ExtensionNewPageRig(ctx, "Places")
      let app = rig.app
      // Side.
      rig.env.run(.newPageInSide)
      try await ctx.waitUntil("a New Page in Side", timeout: 5) { rig.workspace.secondaryTab?.isNewPage == true }
      let side = try ctx.unwrap(rig.workspace.secondaryTab, "Side's page")
      await ctx.sleep(0.5)
      _ = try await rig.openPopup()
      ctx.expect(rig.browser(side) != nil && side.liveState.keptForExtension, "Side's New Page has the tab")
      E2EWindowHelpers.captureWithPopovers(ctx, rig.window, "popup on side new page")
      rig.system.closePopup()
      app.actions.removeTab(side, canUndo: false)

      // A workspace with its own profile, then a private one.
      let profile = app.actions.createProfile(name: "E2E New Page \(Int.random(in: 1000...9999))")
      ctx.onCleanup { app.actions.deleteProfile(profile.id) }
      let own = app.actions.createWorkspace(title: "Own profile", icon: "🧪", goTo: false)
      ctx.onCleanup { await rig.d.e2eDeleteWorkspace(id: own.id.uuidString) }
      app.actions.setProfile(profile.id, for: own)
      let secret = app.actions.createPrivateWorkspace(goTo: false)
      ctx.onCleanup { await rig.d.e2eDeleteWorkspace(id: secret.id.uuidString) }
      for ws in [own, secret] {
        await rig.d.e2eSelectWorkspace(id: ws.id.uuidString)
        try await ctx.waitUntil("on the workspace", timeout: 5) { app.currentWorkspace === ws }
        await ctx.sleep(0.5)
        if ws.primaryTab?.isNewPage != true { rig.env.run(.newPage) }
        try await ctx.waitUntil("its New Page", timeout: 5) { ws.primaryTab?.isNewPage == true }
        let page = try ctx.unwrap(ws.primaryTab, "its New Page")
        // (The extension may be off in another profile: the tab itself is checked.)
        let made = try ctx.unwrap(app.runtime.openTab(behindNewPage: page), "its tab")
        ctx.expectEqual(made.profile, app.runtime.expectedProfile(for: page), "the page's own profile")
        ctx.expect(made.profile != .shared, "never the normal one's")
        if ws === secret { ctx.expect(made.profile.isIncognito, "a private page's tab is private") }
        let typed = try ctx.fixture("/tab", ["n": ws === secret ? "private" : "own"])
        app.navigate(tabID: page.id, to: typed)
        try await ctx.waitUntil("typed: the page", timeout: 10) { made.state.documentURL == typed && !made.state.isLoading }
        ctx.expect(app.runtime.browser(for: page) === made, "in that tab")
        app.actions.removeTab(page, canUndo: false)
      }
    }

    s.test("extensions on new page: Esc closes only the popup and the caret returns to the search with its text; a second Esc gives the page up",
           timeout: 90, requires: [.shellDriver, .commandDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let rig = try await ExtensionNewPageRig(ctx, "Keys")
      let command = try ctx.unwrap(rig.app.commandSystem, "command system")
      let page = try await rig.newPage()
      await E2EInput.type("one", in: rig.window)
      try await ctx.waitUntil("typed in the search", timeout: 3) { command.currentLazySearchModel?.searchText == "one" }
      let popup = try await rig.openPopup()
      try await ctx.waitUntil("the popup has the keyboard", timeout: 3) {
        (rig.window.firstResponder as? NSView)?.isDescendant(of: popup.view) == true
      }
      await E2EInput.type("two", in: rig.window)
      ctx.expectEqual(try await ctx.waitForJS(popup, "document.getElementById('i').value", timeout: 3).string, "two", "typed in the popup")
      await E2EInput.press(.escape, in: rig.window)
      try await ctx.waitUntil("Esc closed the popup", timeout: 3) { rig.system.popup == nil }
      await ctx.sleep(0.4)
      ctx.expect(rig.workspace.tabs.contains(page) && rig.env.isEmbeddedNewPageSearch(rig.env.modals.modal), "New Page and its search stay")
      ctx.expectEqual(command.currentLazySearchModel?.searchText, "one", "with its text")
      await E2EInput.type("six", in: rig.window)
      try await ctx.waitUntil("the caret is after the text", timeout: 3) { command.currentLazySearchModel?.searchText == "onesix" }
      // The extension opens its popup itself: over a New Page it holds, as over a page.
      let asked = await rig.ask(rig.controller, "chrome.action.openPopup().then(() => 'opened')")
      let opened = await ctx.poll(timeout: 3) { rig.system.popup?.handle?.state.isLoading == false }
      ctx.expect(opened, "chrome.action.openPopup() opens it", asked.brief())
      rig.system.closePopup()
      await ctx.sleep(0.4)
      await E2EInput.press(.escape, in: rig.window)
      try await ctx.waitUntil("a second Esc gives New Page up", timeout: 3) { !rig.workspace.tabs.contains(page) }
    }

    s.test("extensions on new page: a question from a site the extension sends the tab to has the keys over New Page and its search, and Esc answers only it",
           timeout: 120, requires: [.shellDriver, .commandDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let rig = try await ExtensionNewPageRig(ctx, "Asked")
      let (app, command) = (rig.app, try ctx.unwrap(rig.app.commandSystem, "command system"))
      // The other origin: a sign-in is remembered for its origin, and the prompt cards' specs use the usual one.
      let site = try ctx.unwrap(ctx.fixtures, "fixtures").url("/auth/basic", ["user": "new", "pass": "page"], alt: true)
      @MainActor func asked(_ page: BrowserTab) -> Bool { PageCards.existingPresenter(for: page.id)?.current != nil }
      @MainActor func kept(_ page: BrowserTab, _ what: String) {
        ctx.expect(rig.workspace.tabs.contains(page) && page.isNewPage && rig.env.isEmbeddedNewPageSearch(rig.env.modals.modal),
                   "\(what): New Page and its search stay", "in the list \(rig.workspace.tabs.contains(page)), New Page \(page.isNewPage)")
        ctx.expectEqual(command.currentLazySearchModel?.searchText, "one", "\(what): with its text")
      }

      let (page, answer) = try await rig.opened(by: "chrome.tabs.create({}).then(t => ({id: t.id}))", "its new tab")
      try await ctx.waitUntil("New Page, its search open", timeout: 5) { page.isNewPage && rig.env.isEmbeddedNewPageSearch(rig.env.modals.modal) }
      await ctx.sleep(0.5)
      await E2EInput.type("one", in: rig.window)
      try await ctx.waitUntil("typed in the search", timeout: 3) { command.currentLazySearchModel?.searchText == "one" }
      let send = "chrome.tabs.update(\(answer["id"].int ?? -1), {url: '\(site.absoluteString)'}).then(() => 1)"

      // A sign-in: its first field takes the keyboard. Esc turns it down.
      for round in ["Esc", "signed in"] {
        _ = await rig.ask(rig.controller, send)
        try await ctx.waitUntil("\(round): the sign-in card", timeout: 10) { asked(page) }
        await ctx.sleep(0.6)
        if round == "Esc" { ctx.capture(rig.window, "sign-in card on new page") }
        kept(page, "\(round), asked")
        let card = PageCards.host(for: page.id)
        ctx.expect(card?.window === rig.window && card?.isHiddenOrHasHiddenAncestor == false, "\(round): the card is on screen")
        await E2EInput.type("new", in: rig.window)
        await ctx.sleep(0.2)
        let field = ((rig.window.firstResponder as? NSTextView)?.delegate as? NSTextField)
        ctx.expect(field.map { PageCardsLayerView.containing($0) != nil } == true && field?.stringValue == "new", "\(round): what's typed is in the card",
                   "\(field.map { "\(type(of: $0)): \($0.stringValue)" } ?? "no field")")
        kept(page, "\(round), typed in the card")
        if round == "Esc" {
          await E2EInput.press(.escape, in: rig.window)
          let gone = await ctx.poll(timeout: 3) { !asked(page) }
          ctx.expect(gone, "Esc turned the sign-in down")
          await ctx.sleep(0.8)
          ctx.log("after Esc: in the list \(rig.workspace.tabs.contains(page)), at \(page.url?.absoluteString ?? "nothing")")
          ctx.expect(rig.workspace.tabs.contains(page), "and only it: the page stays")
          guard rig.workspace.tabs.contains(page) else { return }
          // Turned down, the site shows its own page; back to New Tab for the next.
          if !page.isNewPage {
            _ = await rig.ask(rig.controller, "chrome.tabs.update(\(answer["id"].int ?? -1), {url: 'chrome://newtab'}).then(() => 1)")
            try await ctx.waitUntil("New Page again", timeout: 5) { page.isNewPage && rig.env.isEmbeddedNewPageSearch(rig.env.modals.modal) }
            await ctx.sleep(0.5)
            await E2EInput.type("one", in: rig.window)
            await ctx.sleep(0.3)
          }
        } else {
          await E2EInput.press(.tab, in: rig.window)
          await E2EInput.type("page", in: rig.window)
          await E2EInput.press(.returnKey, in: rig.window)
          try await ctx.waitUntil("signed in with what was typed", timeout: 10) { page.url == site && page.title == "Authorized" }
          ctx.expect(!rig.env.isEmbeddedNewPageSearch(rig.env.modals.modal), "New Page became the site")
        }
      }
      app.actions.removeTab(page, canUndo: false)

      // A certificate: no field in its card, so nothing takes the search's keyboard by itself.
      for (key, chosen) in [(.escape, nil), (.returnKey, 1)] as [(E2EInput.Key, Int?)] {
        let what = chosen == nil ? "certificate, Esc" : "certificate, Return"
        let next = try await rig.newPage()
        _ = try await rig.openPopup()
        rig.system.closePopup(refocusPage: true)
        await ctx.sleep(0.4)
        await E2EInput.type("one", in: rig.window)
        try await ctx.waitUntil("\(what): typed in the search", timeout: 3) { command.currentLazySearchModel?.searchText == "one" }
        let browser = try ctx.unwrap(rig.browser(next), "its tab"), request = StandInClientCertificate()
        let question = try ctx.unwrap(app.runtime.clientCertificates.ask(request, profile: browser.profile, browser: ObjectIdentifier(browser)), "the question")
        app.effects.present(clientCertificate: question, for: next, asking: browser)
        try await ctx.waitUntil("\(what): the card", timeout: 5) { asked(next) }
        await ctx.sleep(0.8)
        if chosen == nil { ctx.capture(rig.window, "certificate card on new page") }
        await E2EInput.press(.downArrow, in: rig.window)
        await E2EInput.type("x", in: rig.window)
        await ctx.sleep(0.2)
        kept(next, "\(what), a letter typed meanwhile")
        await E2EInput.press(key, in: rig.window)
        await ctx.sleep(0.6)
        ctx.expectEqual(request.answers, [chosen], "\(what): the card's answer")
        kept(next, "\(what), answered")
        await E2EInput.type("s", in: rig.window)
        await ctx.sleep(0.3)
        ctx.expectEqual(command.currentLazySearchModel?.searchText, "ones", "\(what): the caret is back in the search")
        app.runtime.clientCertificates.forget(question.server)
        if rig.workspace.tabs.contains(next) { app.actions.removeTab(next, canUndo: false) }
      }
    }

    // Watched every 4 ms from before the call: New Page would only flash.
    s.test("extensions on new page: a new tab the extension fills at once or after reading its storage never shows New Page; a key typed meanwhile isn't the page's before it",
           timeout: 90, requires: [.shellDriver, .commandDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let rig = try await ExtensionNewPageRig(ctx, "Filled")
      _ = try await ctx.js(rig.controller, "(window.typed = '', addEventListener('keydown', e => window.typed += e.key), true)")
      for (name, wait) in [("at once", ""), ("after its storage", "await chrome.storage.local.get(null); "), ("left empty", nil)] {
        for round in 1...3 {
          await rig.showOwnPage()
          await ctx.sleep(0.5)
          let site = try ctx.fixture("/tab", ["n": "filled-\(round)"]), before = Set(rig.workspace.tabs.map(\.id))
          let fill = wait.map { "\($0)await chrome.tabs.update(t.id, {url: '\(site.absoluteString)'})" } ?? ""
          _ = try await ctx.js(rig.controller, "((async () => { const t = await chrome.tabs.create({}); \(fill) })(), true)", userGesture: true)
          var cameAt: Double?, newPageAt: Double?, siteAt: Double?
          let deadline = Date().addingTimeInterval(5)
          while Date() < deadline, siteAt == nil, newPageAt == nil {
            if let tab = rig.workspace.tabs.first(where: { !before.contains($0.id) }) {
              let now = ProcessInfo.processInfo.systemUptime * 1000
              if cameAt == nil {
                cameAt = now
                if wait == nil { await E2EInput.type("k", in: rig.window) }
              }
              if tab.isNewPage { newPageAt = now }
              if tab.url == site { siteAt = now }
            }
            await ctx.sleep(0.004)
          }
          ctx.log("\(name) \(round): New Page \(newPageAt.map { "\(Int($0 - (cameAt ?? 0))) ms" } ?? "never"), the site \(siteAt.map { "\(Int($0 - (cameAt ?? 0))) ms" } ?? "never") after the tab came")
          ctx.expect(wait == nil ? newPageAt != nil : newPageAt == nil && siteAt != nil, "\(name): \(wait == nil ? "New Page" : "the site, never New Page")")
          if let tab = rig.workspace.tabs.first(where: { !before.contains($0.id) }) { rig.app.actions.removeTab(tab, canUndo: false) }
        }
      }
      ctx.expectEqual(try await ctx.js(rig.controller, "window.typed").string, "", "nothing typed into the page before")
    }
  }
}

/// An unpacked extension with a popup, a side panel and a page that runs its calls (`controller`), in a workspace of its own.
@MainActor final class ExtensionNewPageRig {
  let ctx: E2EContext, app: AppState, d: any E2EShellDriving, window: NSWindow
  let system: ExtensionsSystem, env: CommandEnvironment, workspace: Workspace, controller: any BrowserHandle
  let id: String
  private let ownID: String

  /// `tabs => …`: what the specs read of each tab.
  static let brief = "ts => ts.map(t => ({id: t.id, url: t.url, pending: t.pendingUrl, active: t.active, status: t.status}))"

  init(_ ctx: E2EContext, _ name: String) async throws {
    self.ctx = ctx
    (d, window) = try await ctx.shell()
    app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    system = try ctx.unwrap(app.extensions, "extensions")
    env = try ctx.unwrap(app.commandSystem?.env, "commands")
    let (app, system, env) = (app, system, env)
    let tree = try await ctx.workspace(d, "New Page \(name)", tree: [("own", [])])
    ownID = tree["own"]
    workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == tree.ws }, "the workspace")
    id = try await Self.load(ctx)
    let own = try ctx.unwrap(UUID(uuidString: ownID).flatMap(app.library.tab(withID:)), "its page")
    try await ctx.clickRow(d, window, ownID)
    controller = try await ctx.readyBrowser(d, window, ownID)
    let page = try ctx.unwrap(URL(string: "chrome-extension://\(id)/page.html"), "the extension's page")
    app.runtime.navigate(own, to: page)
    let controller = controller
    try await ctx.waitUntil("the extension's page", timeout: 15) { controller.state.documentURL == page && !controller.state.isLoading }
    ctx.onCleanup {
      system.closePopup()
      system.sidePanels.closeShown()
      env.modals.dismiss()
    }
  }

  private static func load(_ ctx: E2EContext) async throws -> String {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-new-page-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let manifest: [String: Any] = ["manifest_version": 3, "name": "Dew E2E New Page", "version": "1.0", "permissions": ["storage", "tabs", "sidePanel"],
                                   "background": ["service_worker": "sw.js"], "action": ["default_popup": "popup.html"],
                                   "side_panel": ["default_path": "panel.html"]]
    try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent("manifest.json"))
    for (file, text) in [
      "sw.js": "chrome.action.onClicked.addListener(t => chrome.storage.local.set({clicked: t}))",
      "page.html": "<!doctype html><title>Controller</title><h1>Controller</h1>",
      "panel.html": "<!doctype html><title>Panel</title><body style='font:14px system-ui;padding:12px'><h3>Side panel</h3>",
      "popup.html": "<!doctype html><title>Popup</title><body style='width:260px;font:14px system-ui;padding:12px'><h3>Popup</h3>"
        + "<input id=i autofocus placeholder='Type here'>",
    ] { try text.write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8) }
    let id = try await ctx.engine.extensions.loadUnpacked(at: folder)
    ctx.onCleanup {
      _ = try? await ctx.engine.extensions.uninstall(id)
      try? FileManager.default.removeItem(at: folder)
    }
    await ctx.engine.extensions.refresh()
    return id
  }

  func browser(_ tab: BrowserTab) -> (any BrowserHandle)? { app.runtime.browser(for: tab) }

  /// Shows `tab` and checks its page is visible, runs frames and draws: a color given only now is in the window's pixels.
  /// Dew's cover stays over an about:blank page, copied or not, so only its frames are checked.
  func expectDraws(_ tab: BrowserTab, _ what: String) async {
    await d.e2eSelectTab(id: tab.id.uuidString)
    guard let b = browser(tab) else {
      ctx.expect(false, "\(what): has a browser")
      return
    }
    paints += 1
    let color = E2ECapture.Pixel(hex: ["#c82828", "#28a03c", "#2850c8", "#c8a028"][paints % 4])
    let paint = "(() => { let e = document.getElementById('painted') || document.documentElement.appendChild(document.createElement('div')); "
      + "e.id = 'painted'; e.style.cssText = 'position:fixed;inset:0;z-index:9999;background:rgb(\(color.r),\(color.g),\(color.b))'; "
      + "window.__drew = 0; requestAnimationFrame(() => requestAnimationFrame(() => { window.__drew = 1 })); return true })()"
    _ = try? await ctx.js(b, paint)
    if tab.urlString != "about:blank" {
      var seen: E2ECapture.Pixel?
      let drawn = await ctx.poll(timeout: 5) {
        seen = E2ECapture.pixel(in: b.view, at: NSPoint(x: b.view.bounds.midX, y: b.view.bounds.midY))
        return seen?.close(to: color, tolerance: 45) == true
      }
      ctx.expect(drawn, "\(what): draws", "\(seen.map(String.init(describing:)) ?? "no pixel"), not \(color); in the window: \(b.view.window === window)")
    }
    var state = ""
    _ = await ctx.poll(timeout: 2) {
      state = (try? await ctx.js(b, "document.visibilityState + ', frames ' + window.__drew"))?.string ?? "no answer"
      return state == "visible, frames 1"
    }
    ctx.expectEqual(state, "visible, frames 1", "\(what): visible, with frames")
    ctx.capture(window, "draws \(what)")
  }
  private var paints = 0

  func showOwnPage() async {
    env.modals.dismiss()
    await d.e2eSelectTab(id: ownID)
    _ = await ctx.poll(timeout: 4) { self.workspace.primaryTab?.id.uuidString == self.ownID }
  }

  /// ⌘T's New Page, its search open.
  func newPage() async throws -> BrowserTab {
    let before = workspace.primaryTab
    env.run(.newPage, keyboardShortcut: true)
    try await ctx.waitUntil("a New Page", timeout: 5) {
      self.workspace.primaryTab !== before && self.workspace.primaryTab?.isNewPage == true && self.env.isEmbeddedNewPageSearch(self.env.modals.modal)
    }
    await ctx.sleep(0.5)
    return try ctx.unwrap(workspace.primaryTab, "New Page")
  }

  /// A click on its button, its popup loaded.
  func openPopup() async throws -> any BrowserHandle {
    system.togglePopup(id)
    try await ctx.waitUntil("its popup", timeout: 8) {
      self.system.popup?.handle?.state.isLoading == false && self.system.popup?.handle?.state.documentURL != nil
    }
    await ctx.sleep(0.4)
    return try ctx.unwrap(system.popup?.handle, "the popup")
  }

  /// Runs `js`, a promise, in `b`: its answer, or `{error}`.
  func ask(_ b: any BrowserHandle, _ js: String) async -> JSONValue {
    _ = try? await ctx.js(b, "(window.__r = null, (async () => { try { return JSON.stringify(await (\(js))) } catch (e) { return JSON.stringify({error: e.message}) } })()"
                            + ".then(v => { window.__r = v || 'null' }), true)", userGesture: true)
    return JSONValue.parse((try? await ctx.waitForJS(b, "window.__r", timeout: 8))?.string ?? "null")
  }

  /// The page `js` (which answers its tab) opens, and that answer.
  func opened(by js: String, _ what: String) async throws -> (BrowserTab, JSONValue) {
    let before = Set(workspace.tabs.map(\.id))
    let answer = await ask(controller, js)
    try await ctx.waitUntil("\(what): a page (\(answer.brief()))", timeout: 8) { self.workspace.tabs.contains { !before.contains($0.id) } }
    let page = try ctx.unwrap(workspace.tabs.first { !before.contains($0.id) }, what)
    ctx.onCleanup { [app] in if !page.liveState.pendingDeletion { app.actions.removeTab(page, canUndo: false) } }
    return (page, answer)
  }
}

/// A New Page an extension's tab is behind, across a quit: two launches on one profile, `scripts/run-e2e.sh
/// extension-new-page-relaunch` (explicit only). The first uses an extension on one and quits; the second finds an
/// ordinary New Page: no tab behind it, and it goes when it's left.
final class ExtensionNewPageRelaunchE2ESuites: E2ESuiteProvider {
  static let workspaceName = "New Page kept over a quit"

  override func suites() -> [E2ESuite] {
    let needs: Set<E2ERequirement> = [.shellDriver, .commandDriver, .fixtures, .realEngine]
    return [
      E2ESuite("extension-new-page-seed", explicitOnly: true) { s in
        s.summary = "Extensions on New Page phase 1: an extension is used on a New Page; Dew quits."
        s.test("extensions on new page, kept over a quit: used on one, then quit (phase 1)", timeout: 90, requires: needs) { ctx in
          let (d, w) = try await ctx.shell()
          let app = try ctx.unwrap(E2EDew.app, "app")
          let a = try await ctx.workspace(d, Self.workspaceName, tree: [("page", [])], urls: [try ctx.fixture("/tab", ["n": "beside"])], keep: true)
          await d.e2eSelectWorkspace(id: a.ws)
          try await ctx.clickRow(d, w, a["page"])
          _ = try await ctx.readyBrowser(d, w, a["page"])
          let page = try ctx.unwrap(app.actions.newPage(openCommandBar: false), "a New Page")
          ctx.expect(app.runtime.openTab(behindNewPage: page) != nil && page.liveState.keptForExtension, "a tab behind it")
          await ctx.sleep(1)
          ctx.runner.requestRealQuit(.appleEvent(reason: nil))
        }
      },
      E2ESuite("extension-new-page-back", explicitOnly: true) { s in
        s.summary = "Extensions on New Page phase 2: relaunched, it's an ordinary New Page."
        s.test("extensions on new page, kept over a quit: an ordinary New Page after it (phase 2)", timeout: 90, requires: needs) { ctx in
          let (d, w) = try await ctx.shell()
          let app = try ctx.unwrap(E2EDew.app, "app")
          let ws = try ctx.unwrap(app.library.workspaces.first { $0.displayTitle.contains(Self.workspaceName) }, "the workspace")
          ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws.id.uuidString) }
          await d.e2eSelectWorkspace(id: ws.id.uuidString)
          await ctx.sleep(1)
          ctx.capture(w, "after a restart")
          let fresh = ws.tabs.filter(\.isNewPage)
          ctx.log("New Pages after the restart: \(fresh.count); in front \(ws.primaryTab?.isNewPage == true)")
          ctx.expect(!ws.tabs.contains { $0.url?.absoluteString == "about:blank" }, "no blank page")
          ctx.expect(fresh.allSatisfy { app.runtime.browser(for: $0) == nil && !$0.liveState.keptForExtension }, "ordinary: no tab behind it")
          let beside = try ctx.unwrap(ws.tabs.first { !$0.isNewPage }, "the page beside it")
          await d.e2eSelectTab(id: beside.id.uuidString)
          try await ctx.waitUntil("left, it goes as any unused one", timeout: 5) { !ws.tabs.contains(where: \.isNewPage) }
        }
      },
    ]
  }
}
