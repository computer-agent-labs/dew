#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

extension UISuites {
  func addExtensionWindowTests(_ s: E2ESuite) {
    s.test("extension windows: a page an extension duplicates comes as a page beside it, pinned as it is, with its Back history", timeout: 120,
           requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      guard Self.hasEngineExport("dew_page_copied_from_v1") else { try ctx.envBlocked("engine without patch 0019's update (a duplicated page is a page)") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      _ = try await ctx.probeExtension()
      let t = try await ctx.workspace(d, "Duplicate", tree: [("first", []), ("original", []), ("last", [])])
      let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      ctx.onCleanup { for card in ctx.popupCards(app) { ctx.closeCard(card, app) } }
      let id = t["original"]
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "the page")
      try await ctx.clickSettledRow(d, w, id)
      let b = try await ctx.readyBrowser(d, w, id)
      let page = try ctx.fixture("/tab", ["n": "duplicated-page"])
      for url in [try ctx.fixture("/nav/a.html"), page] {
        app.runtime.navigate(tab, to: url)
        try await ctx.waitUntil("its page", timeout: 8) { b.state.url == url && !b.state.isLoading }
      }
      _ = try await ctx.waitForJS(b, "document.documentElement.getAttribute('data-dewprobe') === 'cs-ran'", timeout: 15)

      for pinned in [false, true] {
        let what = pinned ? "pinned" : "unpinned"
        if pinned { app.actions.togglePin(tab) }
        ctx.expectEqual(tab.pinned, pinned, "\(what): the page")
        // Another page is in front: the copy still goes beside its original.
        try await ctx.clickSettledRow(d, w, t["last"])
        _ = try await ctx.readyBrowser(d, w, t["last"])
        ctx.capture(w, "duplicated-\(what)-1-before")
        let before = Set(ws.tabs.map(\.id))
        _ = try await ctx.js(b, "(window.postMessage({type: 'dewprobe-request', what: 'tab-op', op: 'duplicate', url: ''}, '*'), true)")
        try await ctx.waitUntil("\(what): a page more", timeout: 10) { ws.tabs.count == before.count + 1 || !ctx.popupCards(app).isEmpty }
        ctx.expect(ctx.popupCards(app).isEmpty, "\(what): no card")
        let copy = try ctx.unwrap(ws.tabs.first { !before.contains($0.id) }, "\(what): the copy")
        try await ctx.waitUntil("\(what): in front", timeout: 5) { ctx.isDisplayed(d, w, copy.id.uuidString) }
        let browser = try await ctx.readyBrowser(d, w, copy.id.uuidString)
        try await ctx.waitUntil("\(what): its address", timeout: 8) { browser.state.url == page && !browser.state.isLoading }
        ctx.expectEqual(ws.tabs.firstIndex(of: copy), ws.tabs.firstIndex(of: tab).map { $0 + 1 }, "\(what): right after its original")
        ctx.expectEqual(copy.pinned, pinned, "\(what): its pin")
        ctx.expect(browser.state.canGoBack, "\(what): its Back history came along")
        try await ctx.waitForFrames(browser)
        ctx.capture(w, "duplicated-\(what)-2-after")
        app.actions.removeTab(copy, canUndo: false, donePinned: true)
      }

      // Dew's own Duplicate stays a page that isn't pinned.
      let before = Set(ws.tabs.map(\.id))
      app.duplicateTab(tab.id, inSide: false, switchToTab: false)
      let own = try ctx.unwrap(ws.tabs.first { !before.contains($0.id) }, "Dew's own copy")
      ctx.expect(!own.pinned, "Dew's own copy of a pinned page isn't pinned")
    }
    s.test("extension windows: its side panel keeps the window it opens, its popup's shows as it closes", timeout: 120,
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let extensions = try ctx.unwrap(app.extensions, "extensions")
      guard extensions.controller.supportsSidePanels else { try ctx.envBlocked("engine without Chromium patch 0014 (extension side panels)") }
      let id = try await ctx.engine.extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/opens-windows"))
      await ctx.engine.extensions.refresh()
      ctx.onCleanup {
        for card in ctx.popupCards(app) { ctx.closeCard(card, app) }
        extensions.closePopup()
        try? await ctx.engine.extensions.uninstall(id)
      }
      try await ctx.waitUntil("Dew lists it", timeout: 10) { extensions.model.info(id) != nil }
      let t = try await ctx.workspace(d, "Windows", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      try await ctx.clickSettledRow(d, w, t["a"])
      try await ctx.waitUntil("the page", timeout: 10) { d.e2eBrowser(tabID: t["a"]) != nil }
      let provider = try ctx.fixture("/extension/opens-windows/provider.html").absoluteString

      @MainActor func open(from page: any BrowserHandle, _ how: String) async throws {
        try await ctx.waitForJS(page, "typeof window.openWindow === 'function'")
        _ = try? await ctx.js(page, "(openWindow(\(ctx.jsString(provider)), \(how)), true)", userGesture: true, timeout: 3)
      }
      @MainActor func card(_ what: String) async throws -> any BrowserHandle {
        try await ctx.waitUntil("\(what): a card", timeout: 10) { ctx.popupCards(app).count == 1 }
        let card = try ctx.unwrap(ctx.popupCards(app).first, what)
        try await ctx.waitForJS(card, "typeof window.finish === 'function'", timeout: 10)
        try await ctx.waitForFrames(card)
        return card
      }
      @MainActor func popup() async throws -> any BrowserHandle {
        extensions.togglePopup(id)
        try await ctx.waitUntil("its popup", timeout: 10) { extensions.popup?.handle != nil }
        return try ctx.unwrap(extensions.popup?.handle, "popup")
      }

      /// A real click on one of its links, once the page holds still.
      @MainActor func click(_ link: String, to url: String? = nil, in page: any BrowserHandle, _ modifiers: NSEvent.ModifierFlags = []) async throws {
        try await ctx.waitForJS(page, "typeof window.setLinks === 'function'")
        _ = try await ctx.js(page, "(setLinks(\(ctx.jsString(url ?? provider))), true)")
        try await ctx.waitForFrames(page)
        let point = try await ctx.waitUntilSteady("\(link) holds still") { try await ctx.windowPoint(for: link, handle: page) }
        await E2EInput.click(at: point, in: try ctx.unwrap(page.view.window, "its window"), modifiers: modifiers)
      }
      /// The one page a click opened, loaded. In front, unless the check leaves that open (`anywhere`).
      @MainActor func opened(_ what: String, anywhere: Bool = false) async throws -> any BrowserHandle {
        try await ctx.waitUntil("\(what): a page", timeout: 10) { ws.tabs.contains { $0.url?.absoluteString == provider } }
        let tab = try ctx.unwrap(ws.tabs.first { $0.url?.absoluteString == provider }, what)
        if !anywhere { try await ctx.waitUntil("\(what): in front", timeout: 5) { d.e2eActiveTabID() == tab.id.uuidString } }
        try await ctx.waitUntil("\(what): its browser", timeout: 10) { d.e2eBrowser(tabID: tab.id.uuidString) != nil }
        let page = try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), what)
        try await ctx.waitForJS(page, "typeof window.finish === 'function'", timeout: 10)
        if !anywhere { try await ctx.waitForFrames(page) }  // a page behind draws none
        ctx.expectEqual(ws.tabs.count, 2, "\(what): one page")
        ctx.expect(ctx.popupCards(app).isEmpty, "\(what): no card")
        return page
      }
      @MainActor func closeOpened() async throws {
        for tab in ws.tabs where tab.id.uuidString != t["a"] { await d.e2eCloseTab(id: tab.id.uuidString) }
        try await ctx.waitUntil("only the first page", timeout: 5) { ws.tabs.count == 1 }
        try await ctx.clickSettledRow(d, w, t["a"])
      }
      // As in Chrome: a link to a window by name, or one that says so, gives the page its opener. A ⌘- or ⇧-click never does.
      let links: [(what: String, link: String, modifiers: NSEvent.ModifierFlags, opener: Bool)] = [
        ("a link with rel=opener", "#opener", [], true), ("a link to a named window", "#named", [], true),
        ("a plain link", "#plain", [], false), ("a ⌘-clicked link", "#opener", .command, false),
      ]
      /// The page a ⇧-click opened is in the right panel, in front there, beside the first page.
      @MainActor func expectBeside(_ page: any BrowserHandle, _ what: String) {
        ctx.expect(ws.secondaryTab.map { d.e2eBrowser(tabID: $0.id.uuidString) === page } ?? false, "\(what): the side page")
        ctx.expect(app.rightPanel.showing && app.rightPanel.sideViewType == .sideWebView, "\(what): in the right panel")
        ctx.expectEqual(d.e2eActiveTabID(), t["a"], "\(what): the main page stays")
      }

      try await ctx.step("the popup: a sized window is a card, and the popup closes") {
        try await open(from: try await popup(), "{sized: true}")
        let window = try await card("the popup's window")
        ctx.expect(extensions.popup == nil, "the popup closed")
        ctx.expectEqual(ws.tabs.count, 1, "no page beside the card")
        ctx.capture(w, "popup-window")
        ctx.closeCard(window, app)
        try await ctx.waitUntil("the card gone", timeout: 5) { ctx.popupCards(app).isEmpty }
      }
      try await ctx.step("the popup: a window with no size is a page, and the popup closes") {
        try await open(from: try await popup(), "{}")
        try await ctx.waitUntil("a page", timeout: 10) { ws.tabs.contains { $0.url?.absoluteString == provider } }
        try await ctx.waitUntil("the popup closed", timeout: 5) { extensions.popup == nil }
        ctx.expectEqual(ws.tabs.count, 2, "one page")
        ctx.expect(ctx.popupCards(app).isEmpty, "no card")
        for tab in ws.tabs where tab.url?.absoluteString == provider { await d.e2eCloseTab(id: tab.id.uuidString) }
        try await ctx.clickSettledRow(d, w, t["a"])
      }

      try await ctx.step("the popup closes itself in the same turn: its window still shows, sized or not") {
        try await open(from: try await popup(), "{sized: true, closing: true}")
        let window = try await card("the closing popup's window")
        try await ctx.waitUntil("the popup closed", timeout: 5) { extensions.popup == nil }
        ctx.expectEqual(ws.tabs.count, 1, "no page beside the card")
        ctx.closeCard(window, app)
        try await ctx.waitUntil("the card gone", timeout: 5) { ctx.popupCards(app).isEmpty }

        try await open(from: try await popup(), "{closing: true}")
        try await ctx.waitUntil("a page", timeout: 10) { ws.tabs.contains { $0.url?.absoluteString == provider } }
        try await ctx.waitUntil("the popup closed", timeout: 5) { extensions.popup == nil }
        ctx.expectEqual(ws.tabs.count, 2, "one page")
        ctx.expect(ctx.popupCards(app).isEmpty, "no card")
        for tab in ws.tabs where tab.url?.absoluteString == provider { await d.e2eCloseTab(id: tab.id.uuidString) }
        try await ctx.clickSettledRow(d, w, t["a"])
      }
      try await ctx.step("the popup is gone before Dew has its window, closed by its page or by Dew: the window shows; that of an ordinary page closing itself goes with it") {
        setenv("DEW_ENGINE_POPUP_HANDOVER_DELAY_MS", "1000", 1)
        defer { unsetenv("DEW_ENGINE_POPUP_HANDOVER_DELAY_MS") }
        for byDew in [false, true] {
          let who = byDew ? "closed by Dew" : "closed by its page"
          for sized in [true, false] {
            let page = try await popup()
            try await open(from: page, "{sized: \(sized), closing: \(!byDew)}")
            if byDew {
              ctx.expect(extensions.popup?.handle === page, "\(who): still open as its window is made")
              extensions.closePopup()
              let late = page.delegate?.browser(page, willOpen: URL(string: provider), disposition: .newBackgroundTab, features: PopupFeatures(),
                                                userGesture: true)
              ctx.expectEqual(late, .block, "\(who): it opens nothing more")
            }
            if sized {
              let window = try await card("\(who), sized")
              ctx.expectEqual(ws.tabs.count, 1, "\(who), sized: no page beside the card")
              ctx.closeCard(window, app)
              try await ctx.waitUntil("the card gone", timeout: 5) { ctx.popupCards(app).isEmpty }
            } else {
              _ = try await opened("\(who), no size")
              try await closeOpened()
            }
            try await ctx.waitUntil("\(who): the popup closed", timeout: 5) { extensions.popup == nil }
          }
        }

        let opener = await d.e2eCreateTab(url: try ctx.fixture("/nav/b.html"), workspaceID: t.ws, parentID: nil, select: true)
        try await ctx.waitUntil("its browser", timeout: 10) { d.e2eBrowser(tabID: opener) != nil }
        let page = try ctx.unwrap(d.e2eBrowser(tabID: opener), "its browser")
        try await ctx.waitForJS(page, "document.readyState === 'complete'")
        let closed = Set(app.actions.recentlyClosed.map(\.id))
        _ = try? await ctx.js(page, "(window.open(\(ctx.jsString(provider)), 'provider'), window.close(), true)", userGesture: true, timeout: 3)
        try await ctx.waitUntil("the page closed itself", timeout: 5) { !ws.tabs.contains { $0.id.uuidString == opener } }
        // Kept, it would reach Dew before its page's tab goes, be that page's subpage and close with it, into the closed pages.
        ctx.expectEqual(app.actions.recentlyClosed.filter { !closed.contains($0.id) }.map(\.id.uuidString), [opener], "a closed page's window: never Dew's")
        ctx.expectEqual(ws.tabs.count, 1, "a closed page's window: no page")
        try await ctx.clickSettledRow(d, w, t["a"])
      }

      try await ctx.step("the popup: a clicked link is a page, and the popup closes") {
        // Its page's opener isn't checked: with the popup closed, the page reads none either way.
        for (what, link, modifiers, _) in links where modifiers.isEmpty {
          try await click(link, in: try await popup())
          _ = try await opened(what)
          try await ctx.waitUntil("\(what): the popup closed", timeout: 5) { extensions.popup == nil }
          if link == "#named" { ctx.capture(w, "popup-link") }
          try await closeOpened()
        }
      }

      /// The page a ⌘-click opened has a row of its own in the sidebar, behind the first page.
      @MainActor func expectBehind(_ what: String) async throws {
        let tab = try ctx.unwrap(ws.tabs.first { $0.url?.absoluteString == provider }, what)
        ctx.expect(tab.parent == nil && !tab.displayInSideView, "\(what): a page of its own")
        ctx.expectEqual(d.e2eActiveTabID(), t["a"], "\(what): the page in front stays")
        try await ctx.waitUntil("\(what): its row", timeout: 5) { d.e2eSidebarRowFrame(tabID: tab.id.uuidString) != nil }
        try await ctx.waitForFrames(try ctx.unwrap(d.e2eBrowser(tabID: t["a"]), "the page in front"))
      }

      try await ctx.step("the popup: ⌘-clicked links open behind and it stays; a ⇧-clicked one is the side page, and it closes") {
        let page = try await popup()
        try await click("#opener", in: page, .command)
        _ = try await opened("a ⌘-clicked link", anywhere: true)
        try await ctx.waitForFrames(page)
        try await expectBehind("a ⌘-clicked link")
        ctx.capture(w, "popup-command-click")
        ctx.expect(extensions.popup?.handle === page, "the popup stays")
        try await click("#opener", to: provider + "?second", in: page, .command)
        try await ctx.waitUntil("a second page", timeout: 10) { ws.tabs.contains { $0.url?.absoluteString == provider + "?second" } }
        ctx.expectEqual(ws.tabs.count, 3, "two pages, one for each")
        ctx.expectEqual(d.e2eActiveTabID(), t["a"], "the page in front stays, again")
        ctx.expect(extensions.popup?.handle === page, "the popup stays, again")
        extensions.closePopup()
        try await closeOpened()

        try await click("#opener", in: try await popup(), .shift)
        let side = try await opened("a ⇧-clicked link", anywhere: true)
        try await ctx.waitForFrames(side)
        ctx.capture(w, "popup-shift-click")
        expectBeside(side, "a ⇧-clicked link")
        try await ctx.waitUntil("the popup closed", timeout: 5) { extensions.popup == nil }
        try await closeOpened()
      }

      let setUp = try await popup()
      try await ctx.waitForJS(setUp, "typeof window.openWindow === 'function'")
      _ = try await ctx.js(setUp, "chrome.runtime.sendMessage({panelOnClick: true}).catch(() => {}).then(() => true)")
      extensions.closePopup()
      try await ctx.waitUntil("its side panel", timeout: 15) {
        if extensions.popup != nil { extensions.closePopup() }
        if extensions.sidePanels.shown == nil, !extensions.sidePanels.isMakingPanels { extensions.togglePopup(id) }
        return extensions.sidePanels.shown != nil
      }
      let panel = try ctx.unwrap(extensions.sidePanels.shown?.handle, "side panel")
      ctx.onCleanup { extensions.sidePanels.closeShown() }

      try await ctx.step("the side panel: its window's answer comes back to it") {
        try await open(from: panel, "{sized: true}")
        let window = try await card("the panel's window")
        ctx.capture(w, "panel-window")
        ctx.expectEqual(try await ctx.js(panel, "seen.made").bool, true, "window.open gave it the window")
        _ = try? await ctx.js(window, "(finish(), true)", userGesture: true, timeout: 3)
        _ = try await ctx.waitForJS(panel, "seen.answer === 'code-42' && seen.closed", timeout: 5)
        try await ctx.waitUntil("the card gone", timeout: 5) { ctx.popupCards(app).isEmpty }
      }
      try await ctx.step("the side panel: a blank window gets its address later, and closed unfinished it's told so") {
        try await open(from: panel, "{sized: true, later: 400}")
        let window = try await card("the panel's blank window")
        ctx.capture(w, "panel-blank-window")
        ctx.closeCard(window, app)
        _ = try await ctx.waitForJS(panel, "seen.closed && !seen.answer", timeout: 5)
        ctx.expect(extensions.sidePanels.shown?.handle === panel, "the panel stays")
        ctx.expectEqual(ws.tabs.count, 1, "no page left behind")
      }
      try await ctx.step("the side panel: a page from its link has its opener, and answers it, only where Chrome gives one") {
        for (what, link, modifiers, opener) in links {
          try await click(link, in: panel, modifiers)
          let page = try await opened(what, anywhere: modifiers == .command)
          ctx.expectEqual(try await ctx.js(page, "window.opener !== null").bool, opener, "\(what): its opener")
          ctx.expect(extensions.sidePanels.shown?.handle === panel, "\(what): the panel stays")
          if link == "#named" { ctx.capture(w, "panel-link") }
          if modifiers == .command {
            try await expectBehind(what)
            ctx.capture(w, "panel-command-click")
          }
          if opener {
            _ = try? await ctx.js(page, "(finish(), true)", userGesture: true, timeout: 3)
            _ = try await ctx.waitForJS(panel, "seen.answer === 'code-42'", timeout: 5)
          }
          try await closeOpened()
        }
      }
      try await ctx.step("the side panel: a named window's link, clicked again, loads in the window already open and brings it to the front") {
        try await click("#named", in: panel)
        let page = try await opened("a named window")
        let tab = d.e2eActiveTabID()
        try await ctx.clickSettledRow(d, w, t["a"])
        try await ctx.waitUntil("the first page in front", timeout: 5) { d.e2eActiveTabID() == t["a"] }
        try await click("#named", to: provider + "?again", in: panel)
        try await ctx.waitUntil("the named window in front", timeout: 10) { d.e2eActiveTabID() == tab }
        try await ctx.waitForJS(page, "location.search === '?again' && typeof window.finish === 'function'", timeout: 10)
        ctx.expectEqual(ws.tabs.count, 2, "no second page")
        try await ctx.waitForFrames(page)
        ctx.capture(w, "panel-named-again")
        _ = try? await ctx.js(page, "(finish(), true)", userGesture: true, timeout: 3)
        _ = try await ctx.waitForJS(panel, "seen.answer === 'code-42'", timeout: 5)
        try await closeOpened()
      }
      try await ctx.step("the side panel: a ⇧-clicked link is the side page, in the panel's place") {
        try await click("#opener", in: panel, .shift)
        let side = try await opened("a ⇧-clicked link", anywhere: true)
        try await ctx.waitForFrames(side)
        ctx.capture(w, "panel-shift-click")
        ctx.expectEqual(try await ctx.js(side, "window.opener !== null").bool, false, "a ⇧-clicked link: its opener")
        expectBeside(side, "a ⇧-clicked link")
        try await ctx.waitUntil("the panel closed", timeout: 5) { extensions.sidePanels.shown == nil }
        try await closeOpened()
      }
    }
  }
}

extension E2EContext {
  /// The pop-up windows shown as cards, in any window.
  func popupCards(_ app: AppState) -> [any BrowserHandle] {
    ModalCards.allPresenters(app).flatMap(\.all).compactMap { if case .popup(let popup, _) = $0 { popup } else { nil } }
  }

  /// Two frames of the page went by, so a capture shows it drawn.
  func waitForFrames(_ page: any BrowserHandle) async throws {
    _ = try await js(page, "new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(() => done(true))))")
  }

  /// Closes a pop-up's card as its close button does.
  func closeCard(_ popup: any BrowserHandle, _ app: AppState) {
    app.runtime.closePopup(popup)
    for list in ModalCards.allPresenters(app) { list.dismissPopup(browserID: popup.id) }
  }
}
