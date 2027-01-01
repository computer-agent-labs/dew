
#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Found: a link opened from another app showed the internal mini-window header (no "Open in"), and
/// its close / pip.exit only closed the window — the page vanished into a workspace that wasn't shown. Now
/// "Keep in" / pip.exit show the page in the main window, switched to. The close
/// light closes quietly instead (the page stays in its workspace). Controls are
/// clicked through `E2EViewFrames` (real events delivered to the mini-window).
extension UISuites {
  func addMiniWindowReturnTests(_ s: E2ESuite) {
    // A toast slides away when it goes: in a mini-window the stack only goes down to its page card's bottom, on the
    // 0.55-damped spring. Its clip's frame went there at once while its layer slid, so AppKit drew none of its cards'
    // words on the way (out of every ancestor's bounds, their visible rect was empty), and the card slid down showing
    // only its icon and Undo's key caps. Here: Done on a link's page with another link's mini-window open, which takes
    // the keyboard and shows the toast; its words stay drawn until the card is gone; and a toast coming mid-slide turns
    // the stack from where it's drawn and comes up whole, also after a resize or a close mid-slide. (The main window's
    // slide away: `toastLife`'s check, every `ui/toast life*`.)
    s.test("mini-window: the Mark as done toast keeps its words while it slides away, and comes back whole mid-slide",
           timeout: 120, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (_, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      var serial = 0
      @MainActor func openLink(_ name: String) async throws -> (tab: BrowserTab, window: NSWindow) {
        serial += 1
        let url = try ctx.fixture("/popup/links.html", ["via": "toast-words-\(name)-\(serial)-\(UUID().uuidString.prefix(6))"])
        if OpenInWorkspaceUseCase.externalLinkPlan(for: url, in: app.library).closePopOut { try ctx.skip("this profile opens links from other apps in the main window") }
        delegate.open(url)
        try await ctx.waitUntil("\(name): the link's mini-window", timeout: 5) { app.effects.miniWindowTabs.contains { $0.url == url } }
        let tab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == url }, "\(name): the link's page")
        let window = try ctx.unwrap(NSApp.windows.first { ($0.windowController as? MiniWindowController)?.tab === tab }, "\(name): its window")
        ctx.env.registerOwnWindow(window)
        ctx.onCleanup { if !tab.liveState.pendingDeletion { app.actions.removeTab(tab, userInitiated: false, canUndo: false) } }
        return (tab, window)
      }
      @MainActor func clearToasts() async throws {
        app.toasts.clearAll()
        await ctx.sleep(1.2)   // motion timing: a slide-out under way ends (the mini-window's page never comes to rest)
      }
      /// Done on a fresh link's page: its mini-window closes, `shows` takes the keyboard and shows the toast. Seconds
      /// since, from then on.
      @MainActor func markDone(_ name: String, shows: NSWindow) async throws -> () -> Double {
        let closing = try await openLink(name)
        closing.window.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("\(name): its mini-window is key", timeout: 3) { closing.window.isKeyWindow }
        await ctx.sleep(0.6)   // motion timing: its opening ends
        let t0 = e2eNowNs()
        env.markDone(.tab(closing.tab.id), source: .keyboardShortcut)
        try ctx.require(app.toasts.toasts.contains { $0.title == BrowserActions.markedAsDoneTitle }, "\(name): the Marked as done toast is up")
        shows.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("\(name): the window showing it is key", timeout: 3) { shows.isKeyWindow }
        return { Double(e2eNowNs() - t0) / 1e9 }
      }
      @MainActor func toastGone() -> Bool { !app.toasts.toasts.contains { $0.title == BrowserActions.markedAsDoneTitle } }

      let held = try await openLink("held")
      let content = try ctx.unwrap(held.window.contentView, "the held mini-window's content")

      // Sliding away (1.5 s after it came), its card keeps its words until it's gone.
      try await clearToasts()
      let since = try await markDone("slides away", shows: held.window)
      var sliding = 0, lost = 0
      _ = await ctx.poll(timeout: max(0, 6 - since()), interval: 0.01) {
        if toastGone() {
          guard let drawn = Self.toastWordsDrawn(in: content) else { return true }
          sliding += 1
          if !drawn { lost += 1 }
        }
        return false
      }
      ctx.expect(sliding > 0 && lost == 0, "the card keeps its words as it slides away", "\(lost) of \(sliding) reads without them")

      let speedWas = Motion.developerFactor
      ctx.onCleanup { Motion.developerFactor = speedWas }
      /// A toast posted mid-way through the slide-out (the card going down) comes up whole: its card at rest over the
      /// window's page, its words drawn. `turns`: in slow motion (`Motion.developerFactor` 8), early in the slide, the
      /// stack turns from where it's drawn as the toast comes, never jumping down to come up from below the window.
      @MainActor func comesBack(_ label: String, turns: Bool = false, midSlide: (() -> Void)? = nil) async throws {
        Motion.developerFactor = turns ? 8 : speedWas
        defer { Motion.developerFactor = speedWas }
        let pace = turns ? 8.0 : 1.0
        try await clearToasts()
        _ = try await markDone(label, shows: held.window)
        try await ctx.waitUntil("\(label): the toast goes", timeout: 4) { toastGone() }
        // Early in the slide, where it's still well above its end (0.15 s in, the spring has taken it ~95 % of the way).
        await ctx.sleep(turns ? 0.02 * pace : 0.15)
        midSlide?()
        if midSlide != nil { await ctx.sleep(1.2) }   // motion timing: the slide-out ends after the change
        let before = Self.toastClipDrawnTop(in: content)
        let id = "e2e.toastWords.\(serial)"
        _ = app.toasts.post(Toast(id: id, title: "Back", text: "Up again", sticky: true))
        ctx.onCleanup { app.toasts.dismiss(id: id) }
        if turns {
          try await ctx.waitUntil("\(label): its card is made", timeout: 2) { E2EViewFrames.frame("toast.\(id)", in: held.window) != nil }
          let after = Self.toastClipDrawnTop(in: content)
          let jump = before.flatMap { b in after.map { abs($0 - b) } }
          ctx.expect(jump.map { $0 <= 15 } == true, "\(label): the stack turns from where it's drawn",
                     "drawn at \(before.map { String(format: "%.1f", $0) } ?? "-") pt, then \(after.map { String(format: "%.1f", $0) } ?? "-") pt as the toast came")
        }
        await ctx.sleep(1.2 * pace)   // motion timing: its slide-in settles, on Motion's (slowed) clock
        let card = try ctx.unwrap(E2EViewFrames.frame("toast.\(id)", in: held.window), "\(label): the new toast's card")
        ctx.expect(content.bounds.contains(card), "\(label): its card rests inside the window", "\(NSStringFromRect(card)) in \(NSStringFromRect(content.bounds))")
        ctx.expect(Self.toastWordsDrawn(in: content) == true, "\(label): its words are drawn")
        ctx.expect(Self.toastCardShownOffset(in: content).map { $0 < 0.5 } == true, "\(label): its card is drawn where it rests",
                   "\(Self.toastCardShownOffset(in: content) ?? -1) pt off")
        app.toasts.dismiss(id: id)
      }
      try await comesBack("after a resize mid-slide") {
        var frame = held.window.frame
        frame.size.height -= 80
        frame.origin.y += 80
        held.window.setFrame(frame, display: true)
      }
      try await comesBack("back mid-slide, slow motion", turns: true)

      // Closed mid-slide: the window goes, and the next toast shows in the main window, whole.
      try await clearToasts()
      await ctx.sleep(3)   // motion timing: the slow pass's motions end
      _ = try await markDone("closed mid-slide", shows: held.window)
      try await ctx.waitUntil("closed mid-slide: the toast goes", timeout: 4) { toastGone() }
      await ctx.sleep(0.15)
      app.actions.removeTab(held.tab, userInitiated: false, canUndo: false)
      try await ctx.waitUntil("closed mid-slide: its mini-window closes", timeout: 3) { !held.window.isVisible }
      w.makeKeyAndOrderFront(nil)
      try await self.waitViewAtRest(ctx, "closed mid-slide: the main window settled") { w.contentView?.superview ?? w.contentView }
      _ = app.toasts.post(Toast(id: "e2e.toastWords.after", title: "After", sticky: true))
      ctx.onCleanup { app.toasts.dismiss(id: "e2e.toastWords.after") }
      try await ctx.waitUntil("closed mid-slide: the next toast shows in the main window", timeout: 3) {
        E2EViewFrames.frame("toast.e2e.toastWords.after", in: w) != nil
      }
      try await self.waitViewAtRest(ctx, "closed mid-slide: the main window's toast settled") { w.contentView?.superview ?? w.contentView }
      ctx.expect(w.contentView.flatMap { Self.toastWordsDrawn(in: $0.superview ?? $0) } == true, "closed mid-slide: the main window's toast has its words")
    }

    s.test("mini-window: a link from another app shows \"Keep in <workspace>\"; clicking it shows the page there in the main window",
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
      ctx.expect(tab.workspace === (plan.targetWorkspace ?? app.actions.workspaceForLoosePages()),
                 "the page is in the workspace the site's rule names (the one in front by default)")
      ctx.expect((mini.windowController as? MiniWindowController)?.state.external == true, "shown as a link from another app")

      // The design: the window's lights, the title pill, then ✓ | Keep in <workspace> | ⌄, all shown.
      try await ctx.waitUntil("\"Keep in\" in the header", timeout: 3) { E2EViewFrames.frame("miniWindow.openIn.\(id)", in: mini) != nil }
      ctx.expect(E2EViewFrames.frame("miniWindow.popOutExit.\(id)", in: mini) == nil, "no pop-in icon (the page isn't in the sidebar yet)")
      ctx.expect(E2EViewFrames.frame("miniWindow.trafficLights.close", in: mini) != nil, "the window's lights")
      let done = try ctx.unwrap(E2EViewFrames.frame("miniWindow.done.\(id)", in: mini), "Done")
      let keep = try ctx.unwrap(E2EViewFrames.frame("miniWindow.openIn.\(id)", in: mini), "Keep in")
      let chevron = try ctx.unwrap(E2EViewFrames.frame("miniWindow.openIn.list.\(id)", in: mini), "⌄ without hovering")
      ctx.expect(done.maxX <= keep.minX + 1 && keep.maxX <= chevron.minX + 1, "✓, then Keep in, then ⌄",
                 "\(NSStringFromRect(done)) \(NSStringFromRect(keep)) \(NSStringFromRect(chevron))")
      mini.makeKeyAndOrderFront(nil)
      try await self.windowAtRest(ctx, "the mini-window settled before its capture", in: mini)
      ctx.capture(mini, "external-mini-window-keep-in")

      await E2EInput.hover(to: NSPoint(x: keep.midX, y: keep.midY), in: mini)
      await E2EInput.click(at: NSPoint(x: keep.midX, y: keep.midY), in: mini)
      try await ctx.waitUntil("the mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: id) == nil }
      try await ctx.waitUntil("the page is shown in the main window", timeout: 3) {
        app.currentWorkspace === tab.workspace && d.e2eActiveTabID() == id
      }
      try await ctx.waitUntil("the main window is key", timeout: 3) { w.isKeyWindow }
      ctx.checkTree(d, "after Keep in")
    }

    s.test("mini-window: a link from another app whose page is already open in the workspace links go to: Done closes it as its close light does, the page kept where it was and not shown",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let previous = app.currentWorkspace
      let inbox = app.actions.createWorkspace(title: "Links land here", icon: "📥", goTo: false)
      let openInWas = app.library.defaultPagePreference.openInWorkspace
      let previewWas = app.library.linkPreviewMode
      app.library.defaultPagePreference.openInWorkspace = PagePreference.OpenInWorkspace(workspaceID: inbox.id)
      app.library.linkPreviewMode = .always
      let home = try await ctx.workspace(d, "Already open home", tree: [("stay", [])])
      let homeWS = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == home.ws }, "home workspace")
      let url = try ctx.fixture("/popup/links.html", ["via": "already-open-\(UUID().uuidString.prefix(8))"])
      let tab = try ctx.unwrap(app.actions.createTab(in: inbox, url: url, switchToTab: false), "existing page in it")
      let id = tab.id.uuidString
      ctx.onCleanup {
        if app.effects.miniWindows.isOpen(tab) { app.effects.closeMiniWindow(tab) }
        app.actions.removeTab(tab, userInitiated: false, canUndo: false)
        app.actions.deleteWorkspace(inbox, undoable: false, userInitiated: false)
        app.library.defaultPagePreference.openInWorkspace = openInWas
        app.library.linkPreviewMode = previewWas
        if let previous, app.library.workspaces.contains(previous) { app.actions.goToWorkspace(previous, userInitiated: false) }
      }
      let plan = OpenInWorkspaceUseCase.externalLinkPlan(for: url, in: app.library)
      try ctx.require(plan.targetWorkspace === inbox && !plan.closePopOut, "the link goes there, in a mini-window")

      try await ctx.step("pointer Done keeps the already-open page where it was, the main window left on its workspace") {
        app.actions.goToWorkspace(homeWS, userInitiated: false)
        try await ctx.waitUntil("on home workspace", timeout: 3) { app.currentWorkspace === homeWS }
        delegate.open(url)
        try await ctx.waitUntil("the already-open page previews in a link mini-window", timeout: 3) {
          d.e2eMiniWindow(tabID: id) != nil && app.effects.miniWindows.showsAlreadyOpenPage(tab)
        }
        ctx.expectEqual(inbox.tabs.filter { $0.url == url }.count, 1, "no copy made there")
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "mini-window")
        ctx.env.registerOwnWindow(mini)
        mini.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("Done on screen", timeout: 3) { E2EViewFrames.frame("miniWindow.done.\(id)", in: mini) != nil }
        let done = try ctx.unwrap(E2EViewFrames.frame("miniWindow.done.\(id)", in: mini), "Done")
        await E2EInput.hover(to: NSPoint(x: done.midX, y: done.midY), in: mini)
        await E2EInput.click(at: NSPoint(x: done.midX, y: done.midY), in: mini)
        try await ctx.waitUntil("Done closes the mini-window", timeout: 3) { d.e2eMiniWindow(tabID: id) == nil }
        try await ctx.waitUntil("Done keeps the page in its workspace without closing it", timeout: 3) {
          !tab.liveState.pendingDeletion && tab.workspace === inbox && inbox.tabs.contains(tab)
        }
        ctx.expect(app.currentWorkspace === homeWS && d.e2eActiveTabID() != id, "Done leaves the main window on its workspace, the page not shown",
                   "\(app.currentWorkspace?.title ?? "none"), active \(d.e2eActiveTabID() ?? "none")")
      }

      try await ctx.step("Done command (shortcut path) keeps the already-open page where it was, not shown") {
        app.actions.goToWorkspace(homeWS, userInitiated: false)
        try await ctx.waitUntil("back on home workspace", timeout: 3) { app.currentWorkspace === homeWS }
        delegate.open(url)
        try await ctx.waitUntil("the already-open page previews again", timeout: 3) {
          d.e2eMiniWindow(tabID: id) != nil && app.effects.miniWindows.showsAlreadyOpenPage(tab)
        }
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "mini-window")
        ctx.env.registerOwnWindow(mini)
        env.markDone(.tab(tab.id), source: .keyboardShortcut)
        try await ctx.waitUntil("markDone closes the mini-window", timeout: 3) { d.e2eMiniWindow(tabID: id) == nil }
        try await ctx.waitUntil("markDone keeps the page in its workspace without closing it", timeout: 3) {
          !tab.liveState.pendingDeletion && tab.workspace === inbox && inbox.tabs.contains(tab)
        }
        ctx.expect(app.currentWorkspace === homeWS && d.e2eActiveTabID() != id, "markDone leaves the main window on its workspace, the page not shown",
                   "\(app.currentWorkspace?.title ?? "none"), active \(d.e2eActiveTabID() ?? "none")")
      }
      ctx.checkTree(d, "after already-open link preview Done")
    }

    s.test("mini-window: \"Open in\" ⌄ lists the workspaces (the page's first, \"– default\"); picking one moves the page there and shows it",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let t = try await ctx.workspace(d, "Open in target", tree: [("home", [])])
      let target = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "target workspace")
      target.icon = "📖"   // reported: the list drew emoji cut flat at the top
      // A link opens in the workspace in front: another than the target.
      _ = try await ctx.workspace(d, "Open in start", tree: [("front", [])])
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
      ctx.expect(tab.workspace !== target, "the page starts in its rule's workspace or the one in front, not the target")
      mini.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the ⌄ button", timeout: 3) { E2EViewFrames.frame("miniWindow.openIn.list.\(id)", in: mini) != nil }
      let chevron = try ctx.unwrap(E2EViewFrames.frame("miniWindow.openIn.list.\(id)", in: mini), "⌄")
      await E2EInput.hover(to: NSPoint(x: chevron.midX, y: chevron.midY), in: mini)
      await E2EInput.click(at: NSPoint(x: chevron.midX, y: chevron.midY), in: mini)

      let rowID = "miniWindow.openIn.workspace.\(target.id.uuidString)"
      @MainActor func listWindow() -> NSWindow? {
        NSApp.windows.first { $0.isVisible && E2EViewFrames.frame("miniWindow.openIn.popover", in: $0) != nil }
      }
      try await ctx.waitUntil("the workspace list shows", timeout: 3) { listWindow() != nil }
      let list = try ctx.unwrap(listWindow(), "workspace list")
      ctx.env.registerOwnWindow(list)
      let listed = OpenInWorkspaceList.workspaces(for: tab, app: app)
      ctx.expect(listed.first === tab.workspace && listed.contains { $0 === target }, "the page's workspace first, the target listed")
      ctx.expect(!listed.contains { $0.isAgents }
                   && E2EViewFrames.frame("miniWindow.openIn.workspace.\(Workspace.agentsWorkspaceId.uuidString)", in: list) == nil,
                 "Dew's store of agents' chats isn't offered, in the list or drawn: no window shows it", "\(listed.map(\.displayTitle))")
      if listed.count > 1, let first = E2EViewFrames.frame("miniWindow.openIn.workspace.\(listed[0].id.uuidString)", in: list),
         let second = E2EViewFrames.frame("miniWindow.openIn.workspace.\(listed[1].id.uuidString)", in: list) {
        ctx.expect(first.minY > second.minY, "the page's workspace is the top row", "\(Int(first.minY)) vs \(Int(second.minY))")
      }
      try await self.windowAtRest(ctx, "the workspace list settled before its capture", in: list)
      ctx.capture(list, "open-in-workspace-list")
      // Newly created, the target is near the end, below the fold (rows are built as they scroll in): the filter brings it up.
      try await ctx.waitUntil("its filter has the keyboard", timeout: 3) { list.isKeyWindow && list.firstResponder is NSTextView }
      await E2EInput.type(target.displayTitle, in: list)
      let row = try await ctx.visibleControl(rowID, in: list, "target row")
      if let full = E2EViewFrames.frame(rowID, in: list), let drawn = Self.emojiInk(inRow: full, of: list) {
        let whole = Self.emojiInk("📖", size: 15, background: drawn.background)
        ctx.expect(whole.map { Double(drawn.pixels) >= 0.95 * Double($0) } ?? false, "the target's emoji icon is drawn whole (not cut at the top)",
                   "\(drawn.pixels) px of ink, whole \(whole ?? -1) px")
      } else {
        ctx.expect(false, "the target row's icon could be drawn")
      }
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

    s.test("mini-window: pip.exit shows the page in the main window, the close light closes it quietly; toasts show in the key mini-window",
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
          try await self.windowAtRest(ctx, "the toast's slide-in settles", in: mini)
          ctx.capture(mini, "mini-window-toast")
          app.toasts.dismiss(id: toast)
        }

        try await ctx.waitUntil("\(control) on screen", timeout: 3) { E2EViewFrames.frame(identifier, in: mini) != nil }
        let button = try ctx.unwrap(E2EViewFrames.frame(identifier, in: mini), control)
        await E2EInput.hover(to: NSPoint(x: button.midX, y: button.midY), in: mini)
        await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: mini)
        try await ctx.waitUntil("\(control) closes the mini-window", timeout: 3) { d.e2eMiniWindow(tabID: popped) == nil }
        if control == "close light" {
          // Closed quietly, the page kept in its workspace; the main window stays on its page.
          _ = await ctx.poll(timeout: 0.4) { d.e2eActiveTabID() != stay }
          ctx.expectEqual(d.e2eActiveTabID(), stay, "the close light: the main window stays on its page")
          ctx.expect(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: popped), "id")) != nil, "the close light: the page is kept")
          continue
        }
        try await ctx.waitUntil("\(control): the page is shown in the main window", timeout: 3) { d.e2eActiveTabID() == popped }
        try await ctx.waitUntil("\(control): the main window is key", timeout: 3) { w.isKeyWindow }
        try await ctx.waitUntil("\(control): the page view is back in the main window", timeout: 3) { ctx.isDisplayed(d, w, popped) }

        try await ctx.clickRow(d, w, stay)
        try await ctx.waitUntil("back on the other page", timeout: 3) { d.e2eActiveTabID() == stay }
      }
      ctx.checkTree(d, "after the mini-window round trips")
    }

    // Found: the page shown in the main window, picked in ⌥⌘N's bar over another app, went into a
    // mini-window; brought back with a click on the pane's "Page open in mini-window" it was frozen: no scrolling, no
    // drawing. Chromium still took the main window as covered (it ignores windows holding no page). The harness's
    // `--disable-backgrounding-occluded-windows` keeps such a page drawing; the page still reports itself hidden.
    s.test("mini-window: the shown page, picked in ⌥⌘N's bar over another app and brought back from the pane, draws and scrolls",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let finder = try ctx.unwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first, "Finder")
      ctx.onCleanup {
        delegate.quickSearch.hide()
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
      }
      let t = try await ctx.workspace(d, "Quick pick", tree: [("feed", [])], urls: [try ctx.fixture("/theme/scroll.html", ["mutate": "0"])])
      let id = try ctx.unwrap(t["feed"], "page")
      let uuid = try ctx.unwrap(UUID(uuidString: id), "page id")
      try await ctx.clickRow(d, w, id)
      let browser = try await ctx.readyBrowser(d, w, id)
      let tab = try ctx.unwrap(app.library.tab(withID: uuid), "page")
      // A title only this page has, to find it in the bar; frames counted to see it draw.
      let token = "frozenfeed\(Int.random(in: 10000...99999))"
      _ = try await ctx.js(browser, "(document.title = '\(token)', window.__frames = 0, (function f() { window.__frames++; requestAnimationFrame(f) })(), 1)")
      try await ctx.waitUntil("the page has its title", timeout: 3) { tab.title?.contains(token) == true }
      @MainActor func shown() async -> String { (try? await ctx.js(browser, "document.visibilityState").string) ?? "?" }

      // The other app's window covers Dew's (an opaque window over the main one).
      let cover = NSWindow(contentRect: w.frame, styleMask: [.borderless], backing: .buffered, defer: false)
      cover.isReleasedWhenClosed = false
      cover.backgroundColor = .gray
      cover.isOpaque = true
      ctx.env.registerOwnWindow(cover)
      ctx.onCleanup { cover.orderOut(nil) }
      cover.order(.above, relativeTo: w.windowNumber)
      finder.activate()
      try await ctx.waitUntil("another app is in front", timeout: 5) { !NSApp.isActive }
      try await ctx.waitUntil("the main window is covered", timeout: 3) { !w.occlusionState.contains(.visible) }
      await ctx.sleep(0.5)  // real time: Chromium takes the main window as covered (its occlusion check runs on its own clock)
      delegate.showQuickSearch(personAsked: true)
      try await ctx.waitUntil("the bar has the keyboard", timeout: 3) {
        delegate.quickSearch.window?.isKeyWindow == true && delegate.quickSearch.window?.firstResponder is NSTextView
      }
      let panel = try ctx.unwrap(delegate.quickSearch.window, "panel")
      ctx.env.registerOwnWindow(panel)
      await E2EInput.type(token, in: panel)
      // Listed as an open page, or as its history entry that jumps to it.
      @MainActor func row() -> Int? {
        system.currentLazySearchModel?.flatOptions.firstIndex {
          switch $0.action {
          case .tab(let tabID, _): tabID == uuid
          case .historyItem(_, let tabID, _): tabID == uuid
          default: false
          }
        }
      }
      let listed = await ctx.poll(timeout: 3) { row() != nil }
      if !listed {
        let model = system.currentLazySearchModel
        ctx.log("typed \"\(model?.searchText ?? "?")\": " + (model?.flatOptions.map { "\($0.action.name) \($0.title)" } ?? []).joined(separator: " | "))
      }
      try await ctx.waitUntil("the open page is listed", timeout: 1) { row() != nil }
      system.currentLazySearchModel?.highlightedIndex = try ctx.unwrap(row(), "row")
      await E2EInput.press(.returnKey, in: panel)
      try await ctx.waitUntil("the page goes into a mini-window", timeout: 5) { d.e2eMiniWindow(tabID: id) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "mini-window")
      ctx.env.registerOwnWindow(mini)
      try await ctx.waitUntil("the page is in the mini-window", timeout: 3) { browser.view.window === mini }
      try await ctx.waitUntil("the panel is gone", timeout: 3) { !delegate.quickSearch.isShown }
      await ctx.sleep(0.5)  // real time: Chromium's occlusion state catches up while the main window is still covered

      // Back to the main window (a click on it: Dew comes forward, the other app's window goes behind it), then a click
      // on the pane's "Page open in mini-window". A step of its own: the other app was in front only before it.
      cover.orderOut(nil)
      // The Finder given the front may not yield to a plain `activate()`: `ensureForeground` takes it (ENV if it can't).
      try await ctx.env.ensureForeground(w)
      try await ctx.step("brought back from the pane, the page shows, draws and scrolls") {
        let placeholder = "content.poppedOutPlaceholder.\(id)"
        try await ctx.waitUntil("the pane shows the page is in a mini-window", timeout: 3) { E2EViewFrames.frame(placeholder, in: w) != nil }
        let area = try ctx.unwrap(E2EViewFrames.frame(placeholder, in: w), "placeholder")
        await E2EInput.hover(to: NSPoint(x: area.midX, y: area.midY), in: w)
        await E2EInput.click(at: NSPoint(x: area.midX, y: area.midY), in: w)
        try await ctx.waitUntil("the mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: id) == nil }
        try await ctx.waitUntil("the page view is back in the main window", timeout: 3) { ctx.isDisplayed(d, w, id) }
        // At once: a stale "covered" leaves it hidden for Chromium's 1 s occlusion delay, then occluded (which the harness's
        // flag shows as visible).
        try await ctx.waitUntil("the page knows it's shown", timeout: 0.5) { await shown() == "visible" }
        _ = await ctx.poll(timeout: 1.2) { await shown() != "visible" }
        ctx.expectEqual(await shown(), "visible", "the page is still shown past that delay")
        let frames = try await ctx.js(browser, "window.__frames").double ?? 0
        _ = await ctx.poll(timeout: 0.5) { ((try? await ctx.js(browser, "window.__frames"))?.double ?? 0) > frames + 5 }
        let framesLater = try await ctx.js(browser, "window.__frames").double ?? 0
        ctx.expect(framesLater > frames + 5, "the page draws within 0.5 s", "\(Int(framesLater - frames)) frames")
        let top = try await ctx.js(browser, "scrollY").double ?? 0
        let page = browser.view.convert(browser.view.bounds, to: nil)
        for _ in 0..<6 {
          E2EInput.scroll(dy: -120, at: NSPoint(x: page.midX, y: page.midY), in: w)
          await ctx.sleep(0.05)  // pacing: wheel events apart, as a hand scrolls
        }
        try await ctx.waitUntil("the wheel scrolls the page", timeout: 3) { (try await ctx.js(browser, "scrollY").double ?? 0) > top + 100 }
      }
    }
  }

  /// Ink pixels in the icon column of an "Open in" list row (10 pt in, 18 pt wide, plus room for an emoji's overflow):
  /// the pixels that differ from the row's background, drawn by AppKit (`cacheDisplay`). A cut emoji has fewer (its top
  /// cut flat: 274 vs 348 for 📖 at 2×), with the same top and bottom.
  @MainActor
  static func emojiInk(inRow row: NSRect, of window: NSWindow) -> (pixels: Int, background: NSColor)? {
    guard let view = window.contentView?.superview ?? window.contentView, let image = E2ECapture.viewImage(view) else { return nil }
    let rowInView = view.convert(row, from: nil)
    let column = NSRect(x: rowInView.minX + 5, y: rowInView.minY, width: 27, height: rowInView.height)
    return inkPixels(image, scale: CGFloat(image.width) / view.bounds.width, flipped: view.isFlipped, viewHeight: view.bounds.height,
                     column: column, backgroundAt: NSPoint(x: rowInView.minX + 2, y: rowInView.midY))
  }

  /// (The emoji drawn on its own is `emojiInk(_:size:background:)`, below.)
  @MainActor
  static func inkPixels(_ image: CGImage, scale: CGFloat, flipped: Bool, viewHeight: CGFloat, column: NSRect,
                                backgroundAt point: NSPoint) -> (pixels: Int, background: NSColor)? {
    func topLeft(_ p: NSPoint) -> CGPoint { CGPoint(x: p.x, y: flipped ? p.y : viewHeight - p.y) }
    guard let bg = E2ECapture.pixel(image, atTopLeftPoint: topLeft(point), scale: scale) else { return nil }
    let top = topLeft(NSPoint(x: column.minX, y: flipped ? column.minY : column.maxY)).y
    var pixels = 0
    for y in Int((top * scale).rounded(.down))..<Int(((top + column.height) * scale).rounded(.up)) {
      for x in Int((column.minX * scale).rounded(.down))..<Int((column.maxX * scale).rounded(.up)) {
        guard let p = E2ECapture.pixel(image, atTopLeftPoint: CGPoint(x: (CGFloat(x) + 0.5) / scale, y: (CGFloat(y) + 0.5) / scale), scale: scale),
              !p.close(to: bg, tolerance: 40) else { continue }
        pixels += 1
      }
    }
    let color = NSColor(srgbRed: CGFloat(bg.r) / 255, green: CGFloat(bg.g) / 255, blue: CGFloat(bg.b) / 255, alpha: 1)
    return pixels > 0 ? (pixels, color) : nil
  }
}

#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

extension UISuites {
  /// The same emoji drawn on its own, unconstrained, on `background`: AppKit's text drawn in a view, the same system
  /// font and size, centered in a canvas 4 × its size. Not an NSTextField label: a label draws an emoji's ink heavier on
  /// a darker background, so it counted more than the row does (the list's translucent fill reads darker: on
  /// 131,120,146 at 2x, 📖 at 15 pt is 843 px as a label, 789 drawn here and in the app's row), and the row, drawn
  /// whole, failed the check.
  @MainActor
  static func emojiInk(_ emoji: String, size: CGFloat, background: NSColor) -> Int? {
    let canvas = NSRect(x: 0, y: 0, width: size * 4, height: size * 4)
    let host = EmojiCanvas(frame: canvas)
    host.emoji = NSAttributedString(string: emoji, attributes: [.font: NSFont.systemFont(ofSize: size)])
    host.background = background
    let window = NSWindow(contentRect: canvas, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    guard let image = E2ECapture.viewImage(host) else { return nil }
    return inkPixels(image, scale: CGFloat(image.width) / canvas.width, flipped: host.isFlipped, viewHeight: canvas.height,
                     column: canvas.insetBy(dx: 2, dy: 2), backgroundAt: NSPoint(x: 1, y: 1))?.pixels
  }

  /// Flipped: the background, and the emoji centered on whole points.
  private final class EmojiCanvas: NSView {
    var emoji = NSAttributedString()
    var background: NSColor = .clear
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
      background.setFill()
      bounds.fill()
      let size = emoji.size()
      emoji.draw(at: NSPoint(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded()))
    }
  }
}

extension UISuites {
  /// Where the stack's clip (the first toast card's) is drawn now, top-down in its superview: its frame's top moved by
  /// its position motions under way (presentation against model). Nil with no card.
  @MainActor
  static func toastClipDrawnTop(in view: NSView) -> CGFloat? {
    func card(_ view: NSView) -> Toasts.Card? { (view as? Toasts.Card) ?? view.subviews.lazy.compactMap(card).first }
    guard let clip = card(view)?.superview else { return nil }
    guard let layer = clip.layer else { return clip.frame.minY }
    var shown = (layer.presentation() ?? layer).position.y - layer.position.y
    if let superlayer = layer.superlayer, !superlayer.contentsAreFlipped() { shown = -shown }
    return clip.frame.minY + shown
  }
}
