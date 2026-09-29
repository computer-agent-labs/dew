import AppKit
import DewCore

/// Found: a link opened from another app showed the internal mini-window header (no "Open in"), and
/// its close / pip.exit only closed the window — the page vanished into a workspace that wasn't shown. Now
/// every way out but Done shows the page in the main window, switched to.
/// Controls are clicked through `E2EViewFrames` (real events delivered to the mini-window).
extension UISuites {
  func addMiniWindowReturnTests(_ s: E2ESuite) {
    s.test("mini-window: a link from another app shows \"Open in <workspace>\"; clicking it shows the page there in the main window",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let url = try ctx.fixture("/popup/links.html", ["via": "external-\(UUID().uuidString.prefix(8))"])
      let plan = OpenInWorkspaceUseCase.externalLinkPlan(for: url, in: app.library)
      if plan.closePopOut { try ctx.skip("this profile opens links from other apps in the main window") }

      delegate.open(url)
      try await ctx.waitUntil("the link's mini-window is open", timeout: 3) { app.effects.miniWindowTabs.contains { $0.url == url } }
      let tab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == url }, "the link's page")
      let id = tab.id.uuidString
      ctx.onCleanup { app.actions.removeTab(tab, canUndo: false) }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.expect(tab.workspace === (plan.targetWorkspace ?? app.library.workspaces.first(where: \.isSharedWithMe)),
                 "the page is in the workspace the site's rule names (Shared with me by default)")
      ctx.expect((mini.windowController as? MiniWindowController)?.state.external == true, "shown as a link from another app")

      try await ctx.waitUntil("\"Open in\" in the header", timeout: 3) { E2EViewFrames.frame("miniWindow.openIn.\(id)", in: mini) != nil }
      ctx.expect(E2EViewFrames.frame("miniWindow.popOutExit.\(id)", in: mini) == nil, "no pip.exit (no window controls)")
      ctx.expect(E2EViewFrames.frame("miniWindow.trafficLights.close", in: mini) == nil, "no traffic lights")
      ctx.expect(E2EViewFrames.frame("miniWindow.done.\(id)", in: mini) != nil, "Done")

      // Hovering the left of the header expands the button and shows the workspace list's ⌄.
      let openIn = try ctx.unwrap(E2EViewFrames.frame("miniWindow.openIn.\(id)", in: mini), "Open in")
      mini.makeKeyAndOrderFront(nil)
      await E2EInput.hover(to: NSPoint(x: openIn.midX, y: openIn.midY), in: mini)
      try await ctx.waitUntil("the ⌄ workspace list button appears", timeout: 2) {
        E2EViewFrames.frame("miniWindow.openIn.list.\(id)", in: mini) != nil
      }
      // The expansion animates (fastSnap): the probe's frame follows it.
      let grew = await ctx.poll(timeout: 2) { (E2EViewFrames.frame("miniWindow.openIn.\(id)", in: mini)?.width ?? 0) > openIn.width + 40 }
      let expanded = try ctx.unwrap(E2EViewFrames.frame("miniWindow.openIn.\(id)", in: mini), "Open in (expanded)")
      ctx.expect(grew, "the button expands to \"Open in <workspace>\"", "\(Int(openIn.width)) → \(Int(expanded.width))")
      await ctx.sleep(0.3)
      ctx.capture(mini, "external-mini-window-open-in")

      await E2EInput.click(at: NSPoint(x: expanded.midX, y: expanded.midY), in: mini)
      try await ctx.waitUntil("the mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: id) == nil }
      try await ctx.waitUntil("the page is shown in the main window", timeout: 3) {
        app.currentWorkspace === tab.workspace && d.e2eActiveTabID() == id
      }
      try await ctx.waitUntil("the main window is key", timeout: 3) { w.isKeyWindow }
      ctx.checkTree(d, "after Open in")
    }

    s.test("mini-window: \"Open in\" ⌄ lists the workspaces (the page's first, \"– default\"); picking one moves the page there and shows it",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let t = try await ctx.workspace(d, "Open in target", tree: [("home", [])])
      let target = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "target workspace")
      let url = try ctx.fixture("/popup/links.html", ["via": "external-\(UUID().uuidString.prefix(8))"])
      if OpenInWorkspaceUseCase.externalLinkPlan(for: url, in: app.library).closePopOut {
        try ctx.skip("this profile opens links from other apps in the main window")
      }

      delegate.open(url)
      try await ctx.waitUntil("the link's mini-window is open", timeout: 3) { app.effects.miniWindowTabs.contains { $0.url == url } }
      let tab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == url }, "the link's page")
      let id = tab.id.uuidString
      ctx.onCleanup { app.actions.removeTab(tab, canUndo: false) }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.expect(tab.workspace !== target, "the page starts in its rule's workspace, not the target")
      mini.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("\"Open in\" in the header", timeout: 3) { E2EViewFrames.frame("miniWindow.openIn.\(id)", in: mini) != nil }
      let openIn = try ctx.unwrap(E2EViewFrames.frame("miniWindow.openIn.\(id)", in: mini), "Open in")
      await E2EInput.hover(to: NSPoint(x: openIn.midX, y: openIn.midY), in: mini)
      try await ctx.waitUntil("the ⌄ button appears", timeout: 2) { E2EViewFrames.frame("miniWindow.openIn.list.\(id)", in: mini) != nil }
      await ctx.sleep(0.4)   // expansion settles
      let chevron = try ctx.unwrap(E2EViewFrames.frame("miniWindow.openIn.list.\(id)", in: mini), "⌄")
      await E2EInput.hover(to: NSPoint(x: chevron.midX, y: chevron.midY), in: mini)
      await E2EInput.click(at: NSPoint(x: chevron.midX, y: chevron.midY), in: mini)

      let rowID = "miniWindow.openIn.workspace.\(target.id.uuidString)"
      @MainActor func listWindow() -> NSWindow? { NSApp.windows.first { $0.isVisible && E2EViewFrames.frame(rowID, in: $0) != nil } }
      try await ctx.waitUntil("the workspace list shows the target workspace", timeout: 3) { listWindow() != nil }
      let list = try ctx.unwrap(listWindow(), "workspace list")
      ctx.env.registerOwnWindow(list)
      if let current = tab.workspace, let first = E2EViewFrames.frame("miniWindow.openIn.workspace.\(current.id.uuidString)", in: list),
         let other = E2EViewFrames.frame(rowID, in: list) {
        ctx.expect(first.minY > other.minY, "the page's workspace is listed first", "\(Int(first.minY)) vs \(Int(other.minY))")
      }
      await ctx.sleep(0.3)
      ctx.capture(list, "open-in-workspace-list")
      // Newly created, the target is last: past the list's 250 pt fold once a run has made enough workspaces.
      let row = try await ctx.visibleControl(rowID, in: list, "target row")
      await E2EInput.hover(to: NSPoint(x: row.midX, y: row.midY), in: list)
      await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: list)

      try await ctx.waitUntil("the mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: id) == nil }
      ctx.expect(tab.workspace === target, "the page moved to the picked workspace")
      try await ctx.waitUntil("the page is shown there in the main window", timeout: 3) {
        app.currentWorkspace === target && d.e2eActiveTabID() == id
      }
      try await ctx.waitUntil("the main window is key", timeout: 3) { w.isKeyWindow }
      ctx.expect(app.library.pagePreference(for: url) == nil, "\"Remember\" off: no site setting written")
      ctx.checkTree(d, "after Open in ⌄")
    }

    s.test("mini-window: pip.exit and the close light show the page in the main window; toasts show in the key mini-window",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Return", tree: [("stay", []), ("popped", [])])
      let (stay, popped) = (t["stay"], t["popped"])
      try await ctx.clickRow(d, w, stay)
      try await ctx.waitUntil("the other page is shown", timeout: 3) { d.e2eActiveTabID() == stay }

      for (control, identifier) in [("pip.exit", "miniWindow.popOutExit.\(popped)"), ("close light", "miniWindow.trafficLights.close")] {
        await d.e2eOpenMiniWindow(tabID: popped)
        try await ctx.waitUntil("mini-window open (\(control))", timeout: 3) { d.e2eMiniWindow(tabID: popped) != nil }
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: popped), "mini-window")
        ctx.env.registerOwnWindow(mini)
        mini.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("mini-window is key", timeout: 3) { mini.isKeyWindow }
        ctx.expect(E2EViewFrames.frame("miniWindow.openIn.\(popped)", in: mini) == nil, "no \"Open in\" for a page popped out from the sidebar")

        if control == "pip.exit" {
          let toast = "e2e.miniWindow.toast"
          _ = app.toasts.post(Toast(id: toast, title: "E2E toast", text: "In the mini-window", sticky: true))
          try await ctx.waitUntil("the toast shows in the key mini-window", timeout: 3) { E2EViewFrames.frame("toast.dismiss.\(toast)", in: mini) != nil }
          await ctx.sleep(0.5)   // slide-in settles
          ctx.capture(mini, "mini-window-toast")
          app.toasts.dismiss(id: toast)
        }

        try await ctx.waitUntil("\(control) on screen", timeout: 3) { E2EViewFrames.frame(identifier, in: mini) != nil }
        let button = try ctx.unwrap(E2EViewFrames.frame(identifier, in: mini), control)
        await E2EInput.hover(to: NSPoint(x: button.midX, y: button.midY), in: mini)
        await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: mini)
        try await ctx.waitUntil("\(control) closes the mini-window", timeout: 3) { d.e2eMiniWindow(tabID: popped) == nil }
        try await ctx.waitUntil("\(control): the page is shown in the main window", timeout: 3) { d.e2eActiveTabID() == popped }
        try await ctx.waitUntil("\(control): the main window is key", timeout: 3) { w.isKeyWindow }
        try await ctx.waitUntil("\(control): the page view is back in the main window", timeout: 3) { ctx.isDisplayed(d, w, popped) }

        try await ctx.clickRow(d, w, stay)
        try await ctx.waitUntil("back on the other page", timeout: 3) { d.e2eActiveTabID() == stay }
      }
      ctx.checkTree(d, "after the mini-window round trips")
    }
  }
}
