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
        await ctx.sleep(0.25)
        // A screen-region shot, kept for a look only: off unless a run sets DEW_E2E_SCREEN_CAPTURE=1 (`screenCaptureAllowed`),
        // as it raises macOS 27's Screen Recording prompt. Not the tooltip drawn in-process: that drawing kept the closed
        // mini-window alive past its close, which is what this spec checks (a test Mac, 16 Nov).
        if let mini, let tip = popover(of: mini),
           let image = E2ECapture.screenImage(in: mini.convertToScreen(button).union(tip.frame).insetBy(dx: -70, dy: -40)),
           let png = E2ECapture.pngData(image) {
          ctx.attach(png, name: "tooltip-mini-window-\(label == "Done" ? "done" : "pop-in").png", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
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

    s.test("mini-window: closed from its \"Open in\" ⌄ list (a link from another app), it leaves no window behind",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let t = try await ctx.workspace(d, "Leftover target", tree: [("home", [])])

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
      weak let mini = d.e2eMiniWindow(tabID: id)
      let number = mini?.windowNumber ?? 0
      try ctx.unwrap(mini, "mini-window").makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("\"Open in\" in the header", timeout: 3) { mini.flatMap { E2EViewFrames.frame("miniWindow.openIn.\(id)", in: $0) } != nil }
      let openIn = try ctx.unwrap(mini.flatMap { E2EViewFrames.frame("miniWindow.openIn.\(id)", in: $0) }, "Open in")
      await E2EInput.hover(to: NSPoint(x: openIn.midX, y: openIn.midY), in: try ctx.unwrap(mini, "mini-window"))
      try await ctx.waitUntil("the ⌄ button appears", timeout: 2) { mini.flatMap { E2EViewFrames.frame("miniWindow.openIn.list.\(id)", in: $0) } != nil }
      await ctx.sleep(0.4)   // expansion settles
      let chevron = try ctx.unwrap(mini.flatMap { E2EViewFrames.frame("miniWindow.openIn.list.\(id)", in: $0) }, "⌄")
      await E2EInput.hover(to: NSPoint(x: chevron.midX, y: chevron.midY), in: try ctx.unwrap(mini, "mini-window"))
      await E2EInput.click(at: NSPoint(x: chevron.midX, y: chevron.midY), in: try ctx.unwrap(mini, "mini-window"))
      let rowID = "miniWindow.openIn.workspace.\(target.id.uuidString)"
      try await ctx.waitUntil("the workspace list shows", timeout: 3) {
        NSApp.windows.contains { $0.isVisible && E2EViewFrames.frame("miniWindow.openIn.popover", in: $0) != nil }
      }
      weak let list = NSApp.windows.first { $0.isVisible && E2EViewFrames.frame("miniWindow.openIn.popover", in: $0) != nil }
      ctx.env.registerOwnWindow(try ctx.unwrap(list, "workspace list"))
      // Rows are built as they scroll in: the filter brings the new (last) workspace up.
      try await ctx.waitUntil("its filter has the keyboard", timeout: 3) { list?.isKeyWindow == true && list?.firstResponder is NSTextView }
      await E2EInput.type(target.displayTitle, in: try ctx.unwrap(list, "workspace list"))
      let row = try await ctx.visibleControl(rowID, in: try ctx.unwrap(list, "workspace list"), "target row")
      await E2EInput.hover(to: NSPoint(x: row.midX, y: row.midY), in: try ctx.unwrap(list, "workspace list"))
      await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: try ctx.unwrap(list, "workspace list"))
      try await ctx.waitUntil("\"Open in\": the mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: id) == nil }
      await expectGone(ctx, "\"Open in\" list", { mini }, number)
      ctx.expect(list == nil || list?.isVisible == false, "\"Open in\" list: the list closed with it")
      ctx.checkTree(d, "after \"Open in\" from the list")
    }
  }
}

/// A visible popover (list) or tooltip attached to `window`.
@MainActor private func popover(of window: NSWindow) -> NSWindow? {
  window.childWindows?.first { $0.isVisible && ($0 is DewToolTipWindow || String(describing: type(of: $0)).contains("Popover")) }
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

/// The closed mini-window (`closed`, held weakly) is released and the window server shows nothing of it.
@MainActor private func expectGone(_ ctx: E2EContext, _ label: String, _ closed: () -> NSWindow?, _ number: Int) async {
  let released = await ctx.poll(timeout: 3) { closed() == nil }
  ctx.expect(released, "\(label): the closed mini-window is released",
             closed().map { "alive: visible \($0.isVisible), popover \(popover(of: $0) != nil), on screen \(onScreen(number))" })
  let gone = await ctx.poll(timeout: 3) { !onScreen(number) }
  ctx.expect(gone, "\(label): nothing of it is left on screen", windowServerInfo(number))
}
