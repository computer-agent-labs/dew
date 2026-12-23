#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Found: closed mini-windows stayed behind as empty, see-through windows in Mission Control. A header button's
/// tooltip (then an `NSPopover`, now its own child window) that was showing when the button closed the window kept the closed window alive; popped out
/// again, the page then went to that closed window instead of the new one. Controls are clicked through
/// `E2EViewFrames` (real events delivered to the mini-window).
extension UISuites {
  func addMiniWindowLeftoverTests(_ s: E2ESuite) {
    s.test("mini-window: closed with a header tooltip showing (pip.exit, Done), it leaves no window behind",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      // It sizes a mini-window in code, which keeps that size for new ones: the size they took is put back.
      let keptSize = app.defaults.string(forKey: MiniWindowRegistry.sizeKey)
      ctx.onCleanup { app.defaults.set(keptSize, forKey: MiniWindowRegistry.sizeKey) }
      let t = try await ctx.workspace(d, "Leftover", tree: [("stay", []), ("popped", []), ("done", [])])
      let (stay, popped, done) = (t["stay"], t["popped"], t["done"])
      try await ctx.clickRow(d, w, stay)
      try await ctx.waitUntil("the other page is shown", timeout: 3) { d.e2eActiveTabID() == stay }

      /// Opens `id`'s mini-window, waits for `identifier`'s tooltip and clicks it. Returns the closed window, weakly.
      @MainActor func closeWithTooltip(_ label: String, _ id: String, _ identifier: String) async throws -> (() -> NSWindow?, Int) {
        await d.e2eOpenMiniWindow(tabID: id)
        try await ctx.waitUntil("\(label): mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: id) != nil }
        weak let mini = d.e2eMiniWindow(tabID: id)
        let number = mini?.windowNumber ?? 0
        try ctx.unwrap(mini, "mini-window").makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("\(label): mini-window is key", timeout: 3) { mini?.isKeyWindow == true }
        // Clear of the screen's edges (`UISuites.keepOffScreenEdges`: a hover in the screen's top right corner didn't
        // reach the app on the test Mac).
        if let m = mini { await UISuites.keepOffScreenEdges(m, ctx) }
        try await ctx.waitUntil("\(label): button on screen", timeout: 3) { mini.flatMap { E2EViewFrames.frame(identifier, in: $0) } != nil }
        let button = try ctx.unwrap(mini.flatMap { E2EViewFrames.frame(identifier, in: $0) }, label)
        await E2EInput.hover(to: NSPoint(x: button.midX, y: button.midY), in: try ctx.unwrap(mini, "mini-window"))
        do {
          try await ctx.waitUntil("\(label): its tooltip shows", timeout: 3) { mini.flatMap(popover(of:)) != nil }
        } catch {
          ctx.log("no tooltip: app active \(NSApp.isActive), mini-window key \(mini?.isKeyWindow == true), front \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
          throw error
        }
        // Faded in: the bubble under the header's button.
        try await ctx.waitUntil("\(label): its tooltip faded in", timeout: 2) {
          mini.flatMap(popover(of:)).map { $0.alphaValue >= 0.99 } ?? false
        }
        // The tooltip's own window, drawn in-process (`E2ECapture.drawnWindowImage`): a screen-region capture raised macOS
        // 27's Screen Recording prompt and sealed the run INVALID. Its pixels aren't read.
        if let mini, let tip = popover(of: mini) {
          ctx.capture(tip, "tooltip-mini-window-\(label == "Done" ? "done" : "pop-in")", drawn: true)
        }
        await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: try ctx.unwrap(mini, "mini-window"))
        try await ctx.waitUntil("\(label): the mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: id) == nil }
        return ({ mini }, number)
      }

      for (label, id, identifier) in [("pip.exit", popped, "miniWindow.popOutExit.\(popped)"),
                                      ("Done", done, "miniWindow.done.\(done)")] {
        let (closed, number) = try await closeWithTooltip(label, id, identifier)
        await expectGone(ctx, label, closed, number)
        if label != "Done" {
          try await ctx.waitUntil("\(label): the page is back in the main window", timeout: 3) { ctx.isDisplayed(d, w, popped) }
          try await ctx.clickRow(d, w, stay)
          try await ctx.waitUntil("\(label): back on the other page", timeout: 3) { d.e2eActiveTabID() == stay }
        }
        // The same page popped out again shows in its new window (a kept closed window would claim it too).
        if label == "pip.exit" {
          await d.e2eOpenMiniWindow(tabID: popped)
          try await ctx.waitUntil("popped out again", timeout: 3) { d.e2eMiniWindow(tabID: popped) != nil }
          let again = try ctx.unwrap(d.e2eMiniWindow(tabID: popped), "mini-window")
          let page = try ctx.unwrap(UUID(uuidString: popped).flatMap(app.findTab), "page")
          let browser = try ctx.unwrap(app.runtime.browser(for: page), "browser")
          try await ctx.waitUntil("the page shows in the new mini-window", timeout: 3) { browser.view.window === again }
          ctx.expect(!(closed().map { onScreen(number) || $0.isVisible } ?? false), "popping the page out again doesn't bring the old window back")
          app.effects.returnFromMiniWindow(page)
          try await ctx.waitUntil("closed again", timeout: 3) { d.e2eMiniWindow(tabID: popped) == nil }
          try await ctx.clickRow(d, w, stay)
        }
      }
      ctx.expect(ctx.tab(d, done) == nil, "Done marked its page done")
      ctx.checkTree(d, "after closing mini-windows with tooltips up")
    }

    s.test("mini-window: a page popped out again stays in the new one while its closed one is still held",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Reopened", tree: [("page", [])])
      let page = t["page"]
      let pageID = try ctx.unwrap(UUID(uuidString: page), "page id")
      let tab = try ctx.unwrap(app.findTab(pageID), "page")
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      ctx.onCleanup { app.effects.miniWindows.close(tabID: pageID) }
      app.effects.openMiniWindows(for: [tab])
      let closed = try ctx.unwrap(d.e2eMiniWindow(tabID: page), "mini-window")
      ctx.env.registerOwnWindow(closed)
      try await ctx.waitUntil("the page shows in the mini-window", timeout: 3) { b.view.window === closed }

      // The closed window is held here (nothing in the app holds one): its views still follow the page.
      app.effects.miniWindows.close(tabID: pageID)
      try await ctx.waitUntil("the page is back in the main window", timeout: 3) { b.view.window === w }
      app.effects.openMiniWindows(for: [tab])
      let again = try ctx.unwrap(d.e2eMiniWindow(tabID: page), "the new mini-window")
      ctx.env.registerOwnWindow(again)
      ctx.expect(again !== closed, "a new window, not the closed one")
      try await ctx.waitUntil("the page shows in the new mini-window", timeout: 3) { b.view.window === again }

      // The closed window lays out last, after the new one took the page.
      @MainActor func layOut(_ view: NSView) {
        view.needsLayout = true
        view.subviews.forEach(layOut)
      }
      let content = try ctx.unwrap(closed.contentView, "the closed window's content")
      layOut(content)
      content.layoutSubtreeIfNeeded()
      ctx.expect(!b.view.isDescendant(of: content), "the closed window doesn't take the page back")
      ctx.expect(b.view.window === again && again.isVisible, "the page stays in the mini-window on screen")
    }

    s.test("mini-window: closed from its \"Open in\" ⌄ list (a link from another app), it leaves no window behind",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let t = try await ctx.workspace(d, "Leftover target", tree: [("home", [])])
      // The link opens in the workspace in front: another than the target.
      _ = try await ctx.workspace(d, "Leftover start", tree: [("front", [])])

      let url = try ctx.fixture("/popup/links.html", ["via": "external-\(UUID().uuidString.prefix(8))"])
      if OpenInWorkspaceUseCase.externalLinkPlan(for: url, in: app.library).closePopOut {
        try ctx.skip("this profile opens links from other apps in the main window")
      }
      let target = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "target workspace")
      delegate.open(url)
      try await ctx.waitUntil("the link's mini-window is open", timeout: 3) { app.effects.miniWindowTabs.contains { $0.url == url } }
      let tab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == url }, "the link's page")
      let id = tab.id.uuidString
      ctx.onCleanup { if ctx.tab(d, id) != nil { app.actions.removeTab(tab, canUndo: false) } }
      // "Open in" moves the page with an Undo step ("Page moved"); the cleanup marks the page done with none, so a later
      // test's ⌘Z would put the done page back in the list. Its steps go with it.
      ctx.onCleanup { app.undoStack.removeAll { _ in true } }
      weak let mini = d.e2eMiniWindow(tabID: id)
      let number = mini?.windowNumber ?? 0
      try ctx.unwrap(mini, "mini-window").makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("\"Open in\" in the header", timeout: 3) { mini.flatMap { E2EViewFrames.frame("miniWindow.openIn.\(id)", in: $0) } != nil }
      let openIn = try ctx.unwrap(mini.flatMap { E2EViewFrames.frame("miniWindow.openIn.\(id)", in: $0) }, "Open in")
      await E2EInput.hover(to: NSPoint(x: openIn.midX, y: openIn.midY), in: try ctx.unwrap(mini, "mini-window"))
      try await ctx.waitUntil("the ⌄ button appears", timeout: 2) { mini.flatMap { E2EViewFrames.frame("miniWindow.openIn.list.\(id)", in: $0) } != nil }
      let chevron = try await ctx.waitUntilSteady("the ⌄ button settled", timeout: 3) {
        mini.flatMap { E2EViewFrames.frame("miniWindow.openIn.list.\(id)", in: $0) }
      }
      await E2EInput.hover(to: NSPoint(x: chevron.midX, y: chevron.midY), in: try ctx.unwrap(mini, "mini-window"))
      await E2EInput.click(at: NSPoint(x: chevron.midX, y: chevron.midY), in: try ctx.unwrap(mini, "mini-window"))
      let rowID = "miniWindow.openIn.workspace.\(target.id.uuidString)"
      try await ctx.waitUntil("the workspace list shows", timeout: 3) {
        NSApp.windows.contains { $0.isVisible && E2EViewFrames.frame("miniWindow.openIn.popover", in: $0) != nil }
      }
      weak let list = NSApp.windows.first { $0.isVisible && E2EViewFrames.frame("miniWindow.openIn.popover", in: $0) != nil }
      ctx.env.registerOwnWindow(try ctx.unwrap(list, "workspace list"))
      // Rows are built as they scroll in: the filter brings the new workspace up.
      try await ctx.waitUntil("its filter has the keyboard", timeout: 3) { list?.isKeyWindow == true && list?.firstResponder is NSTextView }
      await E2EInput.type(target.displayTitle, in: try ctx.unwrap(list, "workspace list"))
      let row = try await ctx.visibleControl(rowID, in: try ctx.unwrap(list, "workspace list"), "target row")
      await E2EInput.hover(to: NSPoint(x: row.midX, y: row.midY), in: try ctx.unwrap(list, "workspace list"))
      await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: try ctx.unwrap(list, "workspace list"))
      try await ctx.waitUntil("\"Open in\": the mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: id) == nil }
      try await ctx.waitUntil("\"Open in\" list: the list closed with it", timeout: 3) { list == nil || list?.isVisible == false }
      // On a real Mac (macOS 27, and 26) the closed mini-window is freed at once, so it's checked as it is, with no moves.
      // The moves are an allowance for virtual Macs: there it can stay alive, with nothing of Dew's holding it, until a
      // mouse event reaches the app a moment after the list has closed. With the test's pointer standing still it was
      // alive 15 s on, and moves sent right as the list closed didn't free it; one a few seconds later did, at once. So on
      // a virtual Mac only, and only while it's still alive, the pointer keeps moving across the main window, as a
      // person's does. A window Dew itself keeps stays alive however the pointer moves.
      if onVirtualMac(), mini != nil {
        var moves = 0
        _ = await ctx.poll(timeout: 5, interval: 0.25) {
          moves += 1
          await E2EInput.move(to: NSPoint(x: w.frame.width * (0.6 - 0.02 * Double(moves % 5)), y: w.frame.height * 0.5), in: w)
          return mini == nil
        }
      }
      await expectGone(ctx, "\"Open in\" list", { mini }, number)
      ctx.checkTree(d, "after \"Open in\" from the list")
    }

    // Measured on macOS 27.2 (2026-11-18): after a link's mini-window closed with the close light and typing in
    // a sign-in pop-up in another, links that reach Dew without activating it (`open -g`; here the app's own handler)
    // opened mini-windows whose header buttons and title pill showed no hover and no tooltip: their hover was dead
    // there while AppKit's tracking areas still heard the pointer (`MiniWindowHoverSurface`).
    s.test("mini-window: after a link's window closed with the close light and typing in a pop-up, the next one's header buttons and title pill show their tooltips",
           timeout: 120, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let home = try await ctx.workspace(d, "Header hover", tree: [("page", []), ("pop", [])])
      try await ctx.clickRow(d, w, home["page"])
      try await ctx.waitUntil("a page shows in the main window", timeout: 5) { ctx.isDisplayed(d, w, home["page"]) }

      /// A link from another app that doesn't activate Dew (the app's handler, as `open -g` reaches it).
      @MainActor func openLink(_ path: String) async throws -> (BrowserTab, NSWindow) {
        let url = try ctx.fixture(path, ["via": "hover-\(UUID().uuidString.prefix(6))"])
        if OpenInWorkspaceUseCase.externalLinkPlan(for: url, in: app.library).closePopOut {
          try ctx.skip("this profile opens links from other apps in the main window")
        }
        delegate.open(url)
        try await ctx.waitUntil("\(path): its mini-window", timeout: 6) { app.effects.miniWindowTabs.contains { $0.url == url } }
        let tab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == url }, "the link's page")
        ctx.onCleanup { if app.library.tab(withID: tab.id) != nil { app.actions.removeTab(tab, canUndo: false) } }
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tab.id.uuidString), "its mini-window")
        ctx.env.registerOwnWindow(mini)
        try await ctx.waitUntil("\(path): key", timeout: 5) { mini.isKeyWindow }
        try await ctx.waitUntil("\(path): header laid out", timeout: 3) { E2EViewFrames.frame("miniWindow.trafficLights.close", in: mini) != nil }
        try await ctx.waitUntilSteady("\(path): header steady", timeout: 3) { E2EViewFrames.frame("miniWindow.trafficLights.close", in: mini) }
        return (tab, mini)
      }
      @MainActor func frame(_ id: String, _ window: NSWindow) throws -> NSRect { try ctx.unwrap(E2EViewFrames.frame(id, in: window), id) }
      @MainActor func closeLight(_ window: NSWindow) async throws {
        let light = try frame("miniWindow.trafficLights.close", window)
        await HIDInput.click(NSPoint(x: light.midX, y: light.midY), in: window)
      }
      /// The pointer from the page onto `id`: its tooltip shows (each one checked and captured, the spec going on).
      @MainActor func tooltipShows(_ id: String, _ label: String, in window: NSWindow) async throws {
        let target = try frame(id, window)
        await HIDInput.move(to: NSPoint(x: window.frame.width / 2, y: window.frame.height / 2), in: window)
        _ = await ctx.poll(timeout: 2) { window.childWindows?.contains { $0.isVisible && $0 is ToolTipWindow } != true }
        await HIDInput.move(to: NSPoint(x: target.midX, y: target.midY), in: window)
        let shown = await ctx.poll(timeout: 3) { window.childWindows?.contains { $0.isVisible && $0 is ToolTipWindow } == true }
        ctx.expect(shown, "\(label): its tooltip shows")
        // The header as it is (faded in: the bubble under it too).
        if shown {
          _ = await ctx.poll(timeout: 2) {
            window.childWindows?.first(where: { $0.isVisible && $0 is ToolTipWindow }).map { $0.alphaValue >= 0.99 } ?? false
          }
        }
        var area = NSRect(x: window.frame.minX, y: window.frame.maxY - 90, width: window.frame.width, height: 90)
        if let tip = window.childWindows?.first(where: { $0.isVisible && $0 is ToolTipWindow }) { area = area.union(tip.frame).insetBy(dx: 0, dy: -10) }
        if let image = E2ECapture.screenImage(in: area), let png = E2ECapture.pngData(image) {
          ctx.attach(png, name: "header-\(shown ? "tooltip" : "no-tooltip")-\(label.replacingOccurrences(of: " ", with: "-")).png", allowedWhenPrivate: true)
        }
      }

      // A link's mini-window closed with the close light.
      let (first, one) = try await openLink("/popup/links.html")
      try await closeLight(one)
      try await ctx.waitUntil("the first mini-window closes", timeout: 4) { d.e2eMiniWindow(tabID: first.id.uuidString) == nil }

      // Another's sign-in pop-up, "dd" typed in its field, the window closed with the close light (the pop-up goes to the
      // main window with its page, and is closed there).
      // Its page's alert answered with Return, a mailto link's "Open <app>?" canceled with Esc, then its sign-in pop-up:
      // the alert and mailto steps are part of the sequence that reproduced on macOS 27 (whether it needs them wasn't
      // measured); the mailto step runs only where a mail handler is set.
      let (second, two) = try await openLink("/dialogs/index.html")
      let b = try ctx.unwrap(d.e2eBrowser(tabID: second.id.uuidString), "page browser")
      let questions = PageCards.presenter(for: second.id)
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
      await HIDInput.click(try await ctx.windowPoint(for: "#alert", handle: b), in: two)
      try await ctx.waitUntil("the alert shows", timeout: 5) { if case .jsDialog? = questions.current { return true } else { return false } }
      try await ctx.waitUntil("the alert takes answers", timeout: 3) { questions.current.map { !PageCards.answerWaiting($0.id) } ?? false }
      await HIDInput.press("\r")
      try await ctx.waitUntil("Return answers it", timeout: 4) { questions.current == nil }
      if NSWorkspace.shared.urlForApplication(toOpen: URL(string: "mailto:e2e@example.invalid")!) != nil {
        _ = try await ctx.js(b, "(function () { var a = document.createElement('a'); a.id = 'e2e-mail'; a.href = 'mailto:e2e@example.invalid'; a.textContent = 'Email us'; a.style.fontSize = '24px'; document.body.prepend(a); return true; })()")
        await HIDInput.click(try await ctx.windowPoint(for: "#e2e-mail", handle: b), in: two)
        try await ctx.waitUntil("\"Open <app>?\" shows", timeout: 5) { if case .externalProtocol? = questions.current { return true } else { return false } }
        try await ctx.waitUntil("it takes answers", timeout: 3) { questions.current.map { !PageCards.answerWaiting($0.id) } ?? false }
        await HIDInput.press("\u{1b}")
        try await ctx.waitUntil("Esc cancels", timeout: 4) { questions.current == nil }
      }
      try await ctx.loadFixture(b, "/popup/opener.html")
      try await ctx.waitForJS(b, "document.readyState === 'complete' && !!document.getElementById('open-manual')", timeout: 15)
      await HIDInput.click(try await ctx.windowPoint(for: "#open-manual", handle: b), in: two)
      try await ctx.waitUntil("the pop-up shows in the mini-window", timeout: 8) { questions.current?.isPopup == true }
      let popup = try ctx.unwrap(d.e2eBrowser(tabID: try ctx.unwrap(d.e2ePresentedPopupTabID(), "pop-up")), "pop-up browser")
      try await ctx.waitUntil("the pop-up is in the mini-window", timeout: 4) { popup.view.window === two }
      try await ctx.waitForJS(popup, "window.__ready === true", timeout: 10)
      _ = try await ctx.js(popup, "(function () { var i = document.createElement('input'); i.id = 'e2e-user'; document.body.prepend(i); return true; })()")
      await HIDInput.click(try await ctx.windowPoint(for: "#e2e-user", handle: popup), in: two)
      try await ctx.waitUntil("the pop-up's field has the keyboard", timeout: 4) { popup.state.isEditableFocused }
      for _ in 0..<2 { await HIDInput.press("d") }
      try await ctx.waitForJS(popup, "document.getElementById('e2e-user').value === 'dd'", timeout: 4)
      _ = try await ctx.js(popup, "(setTimeout(function () { alert('From the pop-up'); }, 0), true)")
      try await ctx.waitUntil("the pop-up's alert shows", timeout: 5) { if case .jsDialog? = questions.current { return true } else { return false } }
      try await ctx.waitUntil("the pop-up's alert takes answers", timeout: 3) { questions.current.map { !PageCards.answerWaiting($0.id) } ?? false }
      await HIDInput.press("\r")
      try await ctx.waitUntil("Return answers it; the pop-up is back", timeout: 4) { questions.current?.isPopup == true }
      try await closeLight(two)
      try await ctx.waitUntil("the second mini-window closes", timeout: 4) { d.e2eMiniWindow(tabID: second.id.uuidString) == nil }
      while case .popup(let handle, _)? = app.cards.top { app.runtime.closePopup(handle); app.cards.topList.dismissPopup(browserID: handle.id) }
      try await self.windowAtRest(ctx, "main window settled", in: w)

      // The next link's ✓ and "Keep in", and a page popped out of the sidebar: pip.exit and ✓.
      let (third, three) = try await openLink("/popup/links.html")
      try await tooltipShows("miniWindow.done.\(third.id.uuidString)", "link done", in: three)
      try await tooltipShows("miniWindow.openIn.\(third.id.uuidString)", "link keep in", in: three)
      // Its title pill too: the title's "Replace current page", the reload its hover brings, and Copy link's tooltip.
      try await tooltipShows("miniWindow.titleArea", "link title", in: three)
      let reload = ["arrow.clockwise", "xmark"]
        .contains { E2EViewFrames.frame("miniWindow.button.\($0)", in: three) != nil }
      ctx.expect(reload, "link title: the pill's hover shows reload")
      try await tooltipShows("miniWindow.button.link", "link copy link", in: three)
      // A real click on "Keep in" (the overlay over it passes clicks through; the header drags the window by its
      // background): the page goes to the main window.
      let keep = try frame("miniWindow.openIn.\(third.id.uuidString)", three)
      let threeFrame = three.frame
      await HIDInput.click(NSPoint(x: keep.midX, y: keep.midY), in: three)
      try await ctx.waitUntil("Keep in: the page shows in the main window", timeout: 4) {
        d.e2eMiniWindow(tabID: third.id.uuidString) == nil && ctx.isDisplayed(d, w, third.id.uuidString)
      }
      ctx.expect(three.frame == threeFrame, "Keep in: the click didn't drag the window", "\(threeFrame) → \(three.frame)")
      let popped = home["pop"]
      await d.e2eOpenMiniWindow(tabID: popped)
      try await ctx.waitUntil("popped out", timeout: 4) { d.e2eMiniWindow(tabID: popped) != nil }
      let four = try ctx.unwrap(d.e2eMiniWindow(tabID: popped), "the popped-out page's mini-window")
      ctx.env.registerOwnWindow(four)
      four.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("popped out and key", timeout: 4) { four.isKeyWindow }
      try await ctx.waitUntil("popped-out header laid out", timeout: 3) { E2EViewFrames.frame("miniWindow.popOutExit.\(popped)", in: four) != nil }
      try await ctx.waitUntilSteady("popped-out header steady", timeout: 3) { E2EViewFrames.frame("miniWindow.popOutExit.\(popped)", in: four) }
      try await tooltipShows("miniWindow.popOutExit.\(popped)", "popped pip exit", in: four)
      try await tooltipShows("miniWindow.done.\(popped)", "popped done", in: four)
      // A real click on ✓: the page is marked done, its mini-window closes.
      let done = try frame("miniWindow.done.\(popped)", four)
      let fourFrame = four.frame
      await HIDInput.click(NSPoint(x: done.midX, y: done.midY), in: four)
      try await ctx.waitUntil("✓: the page is done, its mini-window closed", timeout: 4) {
        d.e2eMiniWindow(tabID: popped) == nil && ctx.tab(d, popped) == nil
      }
      ctx.expect(four.frame == fourFrame, "✓: the click didn't drag the window", "\(fourFrame) → \(four.frame)")
    }
  }
}

/// A visible popover (list) or tooltip attached to `window`.
@MainActor private func popover(of window: NSWindow) -> NSWindow? {
  window.childWindows?.first { $0.isVisible && ($0 is ToolTipWindow || String(describing: type(of: $0)).contains("Popover")) }
}

/// The window server still showing window `number` (on this desktop).
@MainActor private func onScreen(_ number: Int) -> Bool {
  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
  return list.contains { ($0[kCGWindowNumber as String] as? Int) == number }
}

@MainActor private func windowServerInfo(_ number: Int) -> String {
  let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
  guard let info = list.first(where: { ($0[kCGWindowNumber as String] as? Int) == number }) else { return "no such window" }
  return "\(info[kCGWindowBounds as String] ?? "?") alpha \(info[kCGWindowAlpha as String] ?? "?") on screen \(info[kCGWindowIsOnscreen as String] ?? "?")"
    + "; app windows \(NSApp.windows.filter(\.isVisible).map { "\(type(of: $0)) \($0.windowNumber)" })"
}

/// This Mac is a virtual machine (macOS's own `kern.hv_vmm_present`).
func onVirtualMac() -> Bool {
  var present: Int32 = 0
  var size = MemoryLayout<Int32>.size
  return sysctlbyname("kern.hv_vmm_present", &present, &size, nil, 0) == 0 && present == 1
}

/// The closed mini-window (`closed`, held weakly) is released and the window server shows nothing of it.
@MainActor private func expectGone(_ ctx: E2EContext, _ label: String, _ closed: () -> NSWindow?, _ number: Int) async {
  let released = await ctx.poll(timeout: 3) { closed() == nil }
  ctx.expect(released, "\(label): the closed mini-window is released",
             closed().map { "alive: visible \($0.isVisible), popover \(popover(of: $0) != nil), on screen \(onScreen(number))" })
  let gone = await ctx.poll(timeout: 3) { !onScreen(number) }
  ctx.expect(gone, "\(label): nothing of it is left on screen", windowServerInfo(number))
}


/// Real input for a spec that needs what a person's mouse and keyboard do (HID-level CGEvents; posted events skip what
/// the window server does with them): the pointer moving in small steps, clicks, a few keys.
@MainActor private enum HIDInput {
  static let source = CGEventSource(stateID: .hidSystemState)
  static func cg(_ p: NSPoint) -> CGPoint { CGPoint(x: p.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - p.y) }
  static func move(to point: NSPoint, in window: NSWindow, step: CGFloat = 6) async {
    let target = window.convertPoint(toScreen: point), start = NSEvent.mouseLocation
    let n = max(1, Int((hypot(target.x - start.x, target.y - start.y) / step).rounded(.up)))
    for i in 1...n {
      let t = CGFloat(i) / CGFloat(n)
      let p = NSPoint(x: start.x + (target.x - start.x) * t, y: start.y + (target.y - start.y) * t)
      E2ERealInput.post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: cg(p), mouseButton: .left))
      try? await Task.sleep(nanoseconds: 8_000_000)
    }
  }
  static func click(_ point: NSPoint, in window: NSWindow) async {
    await move(to: point, in: window)
    try? await Task.sleep(nanoseconds: 80_000_000)
    let p = cg(window.convertPoint(toScreen: point))
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
      E2ERealInput.post(CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left))
      try? await Task.sleep(nanoseconds: 80_000_000)
    }
    try? await Task.sleep(nanoseconds: 150_000_000)
  }
  /// d, Return or Esc.
  static func press(_ key: Character) async {
    guard let code: CGKeyCode = ["d": 2, "\r": 36, "\u{1b}": 53][key] else { return }
    for down in [true, false] {
      E2ERealInput.post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down))
      try? await Task.sleep(nanoseconds: 70_000_000)
    }
  }
}
