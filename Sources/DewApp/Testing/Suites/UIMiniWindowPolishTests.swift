import AppKit
import DewCore

/// The mini-window design (after comparing with Arc's Little Arc): the main window's title pill
/// (back / forward in it, a click edits the address there), the window's lights always, ✓ next to the way back (the
/// pop-in icon for a page from the sidebar; "Keep in <workspace>" + ⌄ for a link from another app, M opening the list),
/// a one-time tip for links from other apps, and ⌥⌘N from other apps: Lazy Search floating alone (Arc's Little Arc
/// search), what's picked opening in a mini-window.
/// The page with that id (the live model, not a snapshot).
@MainActor private func page(_ id: String) -> BrowserTab? {
  UUID(uuidString: id).flatMap { (NSApp.delegate as? AppDelegate)?.appState?.findTab($0) }
}

/// Back to the main window if it's still in a mini-window (cleanup).
@MainActor private func returnPage(_ id: String) {
  guard let tab = page(id) else { return }
  (NSApp.delegate as? AppDelegate)?.appState?.effects.returnFromMiniWindow(tab)
}

extension UISuites {
  func addMiniWindowPolishTests(_ s: E2ESuite) {
    s.test("mini-window: back and forward sit in the title pill, in the main window and in a mini-window; ✓ then the pop-in icon, no ⌄",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let ids = try await ctx.workspace(d, "Pill", tree: [("t", [])], urls: [try ctx.fixture("/theme/red.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let browser = try await ctx.readyBrowser(d, w, tabID)
      _ = try await browser.evaluateJavaScript("history.pushState({}, '', '/theme/red.html?step=2')")
      try await ctx.waitUntil("back shows", timeout: 3) { E2EViewFrames.frame("topbar.back", in: w) != nil }
      let back = try ctx.unwrap(E2EViewFrames.frame("topbar.back", in: w), "back")
      let pill = try ctx.unwrap(E2EViewFrames.frame("topbar.titleBar", in: w), "title pill")
      ctx.expect(pill.contains(NSPoint(x: back.midX, y: back.midY)), "the main window's back is in its pill",
                 "back \(NSStringFromRect(back)), pill \(NSStringFromRect(pill))")

      await d.e2eOpenMiniWindow(tabID: tabID)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: tabID) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tabID), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.onCleanup { returnPage(tabID) }
      mini.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the mini-window's back", timeout: 3) { E2EViewFrames.frame("miniWindow.back", in: mini) != nil }
      let miniBack = try ctx.unwrap(E2EViewFrames.frame("miniWindow.back", in: mini), "mini back")
      let miniPill = try ctx.unwrap(E2EViewFrames.frame("miniWindow.titleBar.\(tabID)", in: mini), "mini pill")
      ctx.expect(miniPill.contains(NSPoint(x: miniBack.midX, y: miniBack.midY)), "the mini-window's back is in its pill")
      ctx.expect(E2EViewFrames.frame("miniWindow.trafficLights.close", in: mini) != nil, "the window's lights")
      let done = try ctx.unwrap(E2EViewFrames.frame("miniWindow.done.\(tabID)", in: mini), "✓")
      let popIn = try ctx.unwrap(E2EViewFrames.frame("miniWindow.popOutExit.\(tabID)", in: mini), "pop-in icon")
      ctx.expect(done.maxX <= popIn.minX + 1 && popIn.minX - done.maxX < 6, "✓ just left of the pop-in icon",
                 "\(NSStringFromRect(done)) \(NSStringFromRect(popIn))")
      ctx.expect(E2EViewFrames.frame("miniWindow.openIn.list.\(tabID)", in: mini) == nil, "no ⌄ for a page from the sidebar")
      ctx.expect(E2EViewFrames.frame("miniWindow.openIn.\(tabID)", in: mini) == nil, "no \"Keep in\" either")
      await ctx.sleep(0.3)
      ctx.capture(mini, "mini-window-popped-out-header")
    }

    s.test("mini-window: clicking the title pill edits the address in the mini-window; ↩ loads it there; ⌥Space opens it again",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let ids = try await ctx.workspace(d, "Edit here", tree: [("t", [])], urls: [try ctx.fixture("/theme/red.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      _ = try await ctx.readyBrowser(d, w, tabID)
      let id = try ctx.unwrap(UUID(uuidString: tabID), "id")
      await d.e2eOpenMiniWindow(tabID: tabID)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: tabID) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tabID), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.onCleanup {
        system.env.modals.dismiss()
        returnPage(tabID)
      }
      mini.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the mini-window is key", timeout: 3) { mini.isKeyWindow }

      let pill = try ctx.unwrap(E2EViewFrames.frame("miniWindow.titleBar.\(tabID)", in: mini), "pill")
      await E2EInput.hover(to: NSPoint(x: pill.midX, y: pill.midY), in: mini)
      await E2EInput.click(at: NSPoint(x: pill.midX, y: pill.midY), in: mini)
      try await ctx.waitUntil("the bar shows in the mini-window", timeout: 3) {
        system.env.modals.modal?.isLazySearch == true && system.env.modals.showingInMiniWindowTabID == id
      }
      ctx.expect(!CommandModalLayer.showsContent(system.env.modals), "not in the main window")
      try await ctx.waitUntil("the bar's field has the keyboard", timeout: 3) { mini.firstResponder is NSTextView }
      await ctx.sleep(0.3)
      ctx.capture(mini, "mini-window-edit-address")

      let blue = try ctx.fixture("/theme/blue.html")
      await E2EInput.press("a", modifiers: .command, in: mini)
      await E2EInput.type(blue.absoluteString, in: mini)
      await E2EInput.press(.returnKey, in: mini)
      try await ctx.waitUntil("the page loads the address in the mini-window", timeout: 10) {
        page(tabID)?.url?.path == "/theme/blue.html" && d.e2eMiniWindow(tabID: tabID) != nil
      }
      try await ctx.waitUntil("the bar closes", timeout: 3) { system.env.modals.modal == nil }
      let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "browser")
      ctx.expect(browser.view.window === mini, "the page is still in the mini-window")

      await E2EInput.press(" ", modifiers: .option, in: mini)
      try await ctx.waitUntil("⌥Space: the bar shows in the mini-window again", timeout: 3) {
        system.env.modals.modal?.isLazySearch == true && system.env.modals.showingInMiniWindowTabID == id
      }
      await E2EInput.press(.escape, in: mini)
      try await ctx.waitUntil("Esc closes it", timeout: 3) { system.env.modals.modal == nil }
      ctx.expect(d.e2eMiniWindow(tabID: tabID) != nil, "the mini-window stays")
    }

    s.test("mini-window: M opens a link's workspace list; typing filters it and ↩ moves the page there",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let marker = "Mlist \(UUID().uuidString.prefix(6))"
      let t = try await ctx.workspace(d, marker, tree: [("home", [])])
      let (app, tab, mini) = try await ctx.externalMiniWindow(d, "/popup/links.html")
      let target = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "target workspace")
      let id = tab.id.uuidString
      // The header (not the page) has the keyboard: M is Dew's.
      mini.makeFirstResponder(nil)
      await E2EInput.press("m", in: mini)
      let rowID = "miniWindow.openIn.workspace.\(target.id.uuidString)"
      @MainActor func listWindow() -> NSWindow? { NSApp.windows.first { $0.isVisible && E2EViewFrames.frame(rowID, in: $0) != nil } }
      try await ctx.waitUntil("M opens the workspace list", timeout: 3) { listWindow() != nil }
      let list = try ctx.unwrap(listWindow(), "list")
      ctx.env.registerOwnWindow(list)
      try await ctx.waitUntil("its filter has the keyboard", timeout: 3) { list.isKeyWindow && list.firstResponder is NSTextView }
      await E2EInput.type(String(marker.suffix(6)), in: list)
      await ctx.sleep(0.3)
      ctx.capture(list, "mini-window-workspace-list-filtered")
      await E2EInput.press(.returnKey, in: list)
      try await ctx.waitUntil("↩ moved the page there and closed the mini-window", timeout: 3) {
        d.e2eMiniWindow(tabID: id) == nil && tab.workspace === target
      }
      try await ctx.waitUntil("shown there in the main window", timeout: 3) { app.currentWorkspace === target && d.e2eActiveTabID() == id }
      ctx.expect(w.isKeyWindow, "the main window is key")
    }

    s.test("mini-window: M does nothing in a page popped out from the sidebar",
           requires: [.shellDriver, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let ids = try await ctx.workspace(d, "No list", tree: [("t", [])])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      await d.e2eOpenMiniWindow(tabID: tabID)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: tabID) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tabID), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.onCleanup { returnPage(tabID) }
      mini.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the mini-window is key", timeout: 3) { mini.isKeyWindow }
      mini.makeFirstResponder(nil)
      await E2EInput.press("m", in: mini)
      await ctx.sleep(0.5)
      ctx.expect((mini.windowController as? MiniWindowController)?.state.showWorkspaceList == false, "no workspace list")
      ctx.expect(E2EDrivers.commands?.e2ePresentedModalID == nil, "no Move page in the main window")
      ctx.expect(d.e2eMiniWindow(tabID: tabID) != nil, "the mini-window stays")
    }

    s.test("mini-window: the first link from another app shows the tip once; × dismisses it",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let key = MiniWindowRegistry.externalTipShownKey
      let before = app.defaults.bool(forKey: key)
      app.defaults.set(false, forKey: key)
      ctx.onCleanup { app.defaults.set(before, forKey: key) }

      let (_, tab, mini) = try await ctx.externalMiniWindow(d, "/popup/links.html")
      let id = tab.id.uuidString
      try await ctx.waitUntil("the tip shows", timeout: 3) { E2EViewFrames.frame("miniWindow.tip.\(id)", in: mini) != nil }
      await ctx.sleep(0.3)
      ctx.capture(mini, "mini-window-external-tip")
      let dismiss = try await ctx.visibleControl("miniWindow.tip.dismiss", in: mini, "×")
      await E2EInput.click(at: NSPoint(x: dismiss.midX, y: dismiss.midY), in: mini)
      try await ctx.waitUntil("× dismisses it", timeout: 3) { E2EViewFrames.frame("miniWindow.tip.\(id)", in: mini) == nil }
      ctx.expect(app.defaults.bool(forKey: key), "remembered as shown")

      let (_, second, secondMini) = try await ctx.externalMiniWindow(d, "/popup/links.html")
      await ctx.sleep(0.5)
      ctx.expect(E2EViewFrames.frame("miniWindow.tip.\(second.id.uuidString)", in: secondMini) == nil, "not again")
    }

    s.test("mini-window: ⌥⌘N's quick search: the bar floats alone; Esc opens nothing; an address opens in a mini-window",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      ctx.expect(!QuickSearchHotKey.isEnabled, "no system hot key in a test run")
      ctx.onCleanup { delegate.quickSearch.hide() }
      @MainActor func pageCount() -> Int { app.library.workspaces.reduce(0) { $0 + $1.tabs.count } }
      @MainActor func barShown() -> Bool {
        guard let panel = delegate.quickSearch.window else { return false }
        return delegate.quickSearch.isShown && panel.isKeyWindow && system.env.modals.modal?.isQuickSearch == true
          && panel.firstResponder is NSTextView
      }
      let pages = pageCount(), minis = app.effects.miniWindowTabs.count

      // Timings on the real profile.
      let shownAt = ProcessInfo.processInfo.systemUptime
      delegate.showQuickSearch()
      ctx.metric("quick search: field typed in when show returns", barShown() ? 1 : 0, unit: "bool")
      try await ctx.waitUntil("the bar floats in its own panel, its field typed in", timeout: 3) { barShown() }
      ctx.metric("quick search: bar ready", (ProcessInfo.processInfo.systemUptime - shownAt) * 1000)
      let panel = try ctx.unwrap(delegate.quickSearch.window, "panel")
      ctx.env.registerOwnWindow(panel)
      // At the screen's top-right corner, as Arc shows its search (2026-10-29).
      if let visible = panel.screen?.visibleFrame {
        ctx.expect(abs(visible.maxX - panel.frame.maxX) < 1 && abs(visible.maxY - panel.frame.maxY) < 1,
                   "the bar sits at the screen's top-right corner", "panel \(NSStringFromRect(panel.frame)), screen \(NSStringFromRect(visible))")
      }
      ctx.expect(!CommandModalLayer.showsContent(system.env.modals), "not in the main window")
      ctx.expect(app.effects.miniWindowTabs.count == minis, "no mini-window yet")
      await ctx.sleep(0.3)
      ctx.capture(panel, "quick-search-panel")
      await E2EInput.press(.escape, in: panel)
      try await ctx.waitUntil("Esc closes it", timeout: 3) { !delegate.quickSearch.isShown && system.env.modals.modal == nil }
      ctx.expectEqual(pageCount(), pages, "nothing opened")

      // Its × closes it too (2026-10-29).
      delegate.showQuickSearch()
      try await ctx.waitUntil("shown again for the ×", timeout: 3) { barShown() }
      let close = try await ctx.visibleControl("lazySearch.close", in: panel, "×")
      await E2EInput.hover(to: NSPoint(x: close.midX, y: close.midY), in: panel)
      await E2EInput.click(at: NSPoint(x: close.midX, y: close.midY), in: panel)
      try await ctx.waitUntil("× closes it", timeout: 3) { !delegate.quickSearch.isShown && system.env.modals.modal == nil }
      // And ⌘W (a borderless panel refuses `performClose` unless it's routed).
      delegate.showQuickSearch()
      try await ctx.waitUntil("shown again for ⌘W", timeout: 3) { barShown() }
      await E2EInput.press("w", modifiers: .command, in: panel)
      try await ctx.waitUntil("⌘W closes it", timeout: 3) { !delegate.quickSearch.isShown && system.env.modals.modal == nil }
      ctx.expectEqual(pageCount(), pages, "still nothing opened")
      ctx.expectEqual(pageCount(), pages, "nothing opened")
      ctx.expectEqual(app.effects.miniWindowTabs.count, minis, "no mini-window")

      delegate.showQuickSearch()
      // Typed at once, as the keys follow ⌥⌘N: no letter is lost while the bar opens.
      let url = try ctx.fixture("/theme/blue.html", ["via": "quick-\(UUID().uuidString.prefix(8))"])
      await E2EInput.type(url.absoluteString, in: panel)
      ctx.expectEqual(system.currentLazySearchModel?.searchText ?? "", url.absoluteString, "every letter typed right after it opened")
      let pickedAt = ProcessInfo.processInfo.systemUptime
      await E2EInput.press(.returnKey, in: panel)
      try await ctx.waitUntil("the address opens in a mini-window", timeout: 5) { app.effects.miniWindowTabs.contains { $0.url == url } }
      ctx.metric("quick search: ↩ to the mini-window", (ProcessInfo.processInfo.systemUptime - pickedAt) * 1000)
      let tab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == url }, "page")
      ctx.onCleanup { app.actions.removeTab(tab, canUndo: false) }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tab.id.uuidString), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.expect((mini.windowController as? MiniWindowController)?.state.external == true, "a link's kind: \"Keep in <workspace>\"")
      try await ctx.waitUntil("the panel is gone", timeout: 3) { !delegate.quickSearch.isShown }
      _ = w
    }

    s.test("mini-window: ⌥⌘N's bar takes the keyboard over another app without bringing Dew forward; a click away closes it",
           requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let finder = try ctx.unwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first, "Finder")
      ctx.onCleanup {
        delegate.quickSearch.hide()
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
      }
      // Found (2026-10-29): a title-pill tip shown as another app came forward stayed up next to the bar.
      @MainActor func tipShown() -> Bool { NSApp.windows.contains { $0.isVisible && String(describing: type(of: $0)).contains("Popover") } }
      let pill = try ctx.unwrap(E2EViewFrames.frame("topbar.titleBar", in: w), "title pill")
      w.makeKeyAndOrderFront(nil)
      await E2EInput.hover(to: NSPoint(x: pill.midX, y: pill.midY), in: w)
      let tipBefore = await ctx.poll(timeout: 3) { tipShown() }
      ctx.log("pill tip before the other app came forward: \(tipBefore)")
      finder.activate()
      try await ctx.waitUntil("another app is in front", timeout: 5) { !NSApp.isActive }
      try await ctx.waitUntil("the tip went with Dew", timeout: 2) { !tipShown() }
      delegate.showQuickSearch()
      try await ctx.waitUntil("the bar has the keyboard", timeout: 3) {
        delegate.quickSearch.window?.isKeyWindow == true && delegate.quickSearch.window?.firstResponder is NSTextView
      }
      // The panel holding the keyboard counts as active for AppKit; what matters is the app in front.
      ctx.expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == finder.processIdentifier,
                 "Dew isn't brought forward (the other app stays in front, Dew's windows behind it)",
                 NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none")
      ctx.expect(system.env.modals.modal?.isQuickSearch == true, "the bar")
      await ctx.sleep(0.6)
      ctx.expect(!tipShown(), "no Dew tip shows with the bar")
      // Where it shows on the desktop (the request): Dew's other windows made see-through for the shot, as the
      // app in front would cover them (the capture can't draw other apps' windows). Not ordered out: the last browser
      // window leaving the screen ends the app.
      let panel = try ctx.unwrap(delegate.quickSearch.window, "panel")
      if let screen = panel.screen {
        let others = NSApp.windows.filter { $0.isVisible && $0 !== panel && $0.alphaValue > 0 }
        others.forEach { $0.alphaValue = 0 }
        ctx.onCleanup { others.forEach { $0.alphaValue = 1 } }
        await ctx.sleep(0.4)
        ctx.captureScreen(screen, "quick-search-on-desktop")
        await E2EInput.type("github", in: panel)
        await ctx.sleep(0.8)
        ctx.captureScreen(screen, "quick-search-on-desktop-typed")
        others.forEach { $0.alphaValue = 1 }
      }
      w.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("another window taking the keyboard closes it", timeout: 3) {
        !delegate.quickSearch.isShown && system.env.modals.modal == nil
      }
    }

    s.test("mini-window: the close light keeps a link's page in its workspace without showing the main window",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let before = d.e2eActiveTabID()
      let (app, tab, mini) = try await ctx.externalMiniWindow(d, "/popup/links.html")
      let id = tab.id.uuidString
      let workspace = tab.workspace
      let light = try ctx.unwrap(E2EViewFrames.frame("miniWindow.trafficLights.close", in: mini), "close light")
      await E2EInput.hover(to: NSPoint(x: light.midX, y: light.midY), in: mini)
      await E2EInput.click(at: NSPoint(x: light.midX, y: light.midY), in: mini)
      try await ctx.waitUntil("the mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: id) == nil }
      await ctx.sleep(0.4)
      ctx.expect(app.library.tab(withID: tab.id) != nil && tab.workspace === workspace, "the page is kept in its workspace")
      ctx.expectEqual(d.e2eActiveTabID(), before, "the main window stays on its page")
      _ = w
    }
  }
}
