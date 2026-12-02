#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// More browser windows on one session: with the window showing workspace B closed, the first window's workspace B
/// has all the changes made in the other window. ⌘N, D and ⇧⌘W are
/// real key presses in the window they are meant for; switching a window's workspace is setup (the action a tile runs).
extension UISuites {
  func addWindowsTests(_ s: E2ESuite) {
    // A background run counts as Dew in front (`PanelKeyboard.frontOverride`): the window a test brings forward is the key
    // one to Dew (`E2EEnvironment.ensureForeground`), and the one that was key isn't any more, as bringing a window forward
    // does with Dew in front.
    s.test("windows: in a background run, the window a test brings forward is the key one to Dew, and only it",
           requires: [.shellDriver]) { ctx in
      guard E2EBackground.enabled else { try ctx.skip("background mode only: in front, AppKit makes the windows key") }
      let (d, w) = try await ctx.shell()
      let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      ctx.expect(first.isKeyWindow, "the test's window is the key one to Dew")
      let made = try await ctx.workspace(d, "Second window", tree: [])
      let other = try ctx.unwrap(first.library.workspace(withID: try ctx.unwrap(UUID(uuidString: made.ws), "id")), "workspace")
      let second = windows.openWindow(showing: other, frame: NSRect(x: w.frame.minX + 60, y: w.frame.minY + 40, width: 900, height: 640))
      let w2 = try ctx.unwrap(second.window, "second window")
      ctx.onCleanup { if !second.isClosed { w2.close() } }
      try await ctx.env.ensureForeground(w2)
      ctx.expect(second.isKeyWindow && !second.showsInactiveDim, "the window brought forward is the key one to Dew, not dimmed")
      ctx.expect(!first.isKeyWindow && first.showsInactiveDim, "the window that was key isn't any more, and dims")
      try await ctx.env.ensureForeground(w)
      ctx.expect(first.isKeyWindow && !second.isKeyWindow, "brought forward again, the first window is the key one and the second isn't")
    }

    s.test("windows: what a second window does in workspace B is in B in the first window once the second closes", timeout: 90,
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let first = try ctx.unwrap(delegate.appState, "app state")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      let a = try await ctx.workspace(d, "Window A", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let b = try await ctx.workspace(d, "Window B", tree: [("b", [])], urls: [try ctx.fixture("/nav/b.html")])
      let workspaceA = try ctx.unwrap(first.library.workspaces.first { $0.id.uuidString == a.ws }, "workspace A")
      let workspaceB = try ctx.unwrap(first.library.workspaces.first { $0.id.uuidString == b.ws }, "workspace B")
      await d.e2eSelectWorkspace(id: a.ws)
      _ = try await ctx.readyBrowser(d, w, a["a"])

      // ⌘N: a second window, in front and active.
      try await ctx.env.ensureForeground(w)
      await E2EInput.press("n", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘N opens a second window, the active one", timeout: 4) {
        windows.open.count == 2 && windows.active !== first && windows.active?.window?.isKeyWindow == true
      }
      let second = try ctx.unwrap(windows.active, "second window's state")
      let w2 = try ctx.unwrap(second.window, "second window")
      ctx.onCleanup { if !second.isClosed { w2.close() } }
      try await ctx.env.ensureForeground(w2)
      ctx.expect(first.currentWorkspace === workspaceA, "the first window still shows A")

      // The second window goes to B; the first keeps A on screen.
      await d.e2eSelectWorkspace(id: b.ws)
      try await ctx.waitUntil("the second window shows B's page", timeout: 10) { ctx.isDisplayed(d, w2, b["b"]) }
      ctx.expect(second.currentWorkspace === workspaceB && first.currentWorkspace === workspaceA, "B in the second window, A in the first")
      ctx.expect(d.e2eBrowser(tabID: a["a"])?.view.window === w, "A's page is still in the first window")
      ctx.capture(w2, "windows-second-on-b")

      // Work in B from the second window: a page opened there, then D (a real key in that window) marks it done; another
      // page opened; the workspace renamed.
      let done = try ctx.unwrap(second.actions.createTab(in: workspaceB, url: try ctx.fixture("/nav/c.html"), switchToTab: true), "page c")
      try await ctx.waitUntil("page c shows in the second window", timeout: 10) { ctx.isDisplayed(d, w2, done.id.uuidString) }
      try await ctx.env.ensureForeground(w2)
      await E2EInput.press("d", in: w2)
      try await ctx.waitUntil("D in the second window marks its page done", timeout: 4) {
        !workspaceB.tabs.contains { $0 === done && !$0.liveState.pendingDeletion }
      }
      ctx.expect(ctx.tab(d, a["a"]) != nil, "the first window's page is untouched")
      let kept = try ctx.unwrap(second.actions.createTab(in: workspaceB, url: try ctx.fixture("/tab", ["n": "kept"]), switchToTab: true),
                                "kept page")
      try await ctx.waitUntil("the kept page shows in the second window", timeout: 10) { ctx.isDisplayed(d, w2, kept.id.uuidString) }
      second.actions.editWorkspace(workspaceB, title: "E2E Window B renamed")

      // ⇧⌘W closes the second window; the first is the active one again, still on A.
      try await ctx.env.ensureForeground(w2)
      await E2EInput.press("w", modifiers: [.command, .shift], in: w2)
      try await ctx.waitUntil("⇧⌘W closes the second window", timeout: 4) { windows.open.count == 1 && second.isClosed }
      try await ctx.waitUntil("the first window is active again", timeout: 4) { windows.active === first }
      ctx.expect(first.currentWorkspace === workspaceA, "the first window shows A")
      ctx.expect(first.library.workspaces.contains(workspaceB), "B is still there")

      // Back in the first window, B has everything the second window did.
      try await ctx.env.ensureForeground(w)
      await d.e2eSelectWorkspace(id: b.ws)
      try await ctx.waitUntil("the first window shows B's last page", timeout: 10) { ctx.isDisplayed(d, w, kept.id.uuidString) }
      let live = workspaceB.tabs.filter { !$0.liveState.pendingDeletion }.map(\.id.uuidString)
      ctx.expectEqual(Set(live), [b["b"], kept.id.uuidString], "B's pages: b and the kept page, not the one marked done")
      ctx.expectEqual(workspaceB.title, "E2E Window B renamed", "B's new name")
      ctx.capture(w, "windows-first-on-b-after-close")
      ctx.checkTree(d, "after the second window closed")
    }

    // ⌘W on an emptied workspace closes its window while another is open; Undo opens it again on that workspace where it
    // was, and a second Undo brings its page back. ⇧⌘W and the close light on a window with its page: Undo opens it again
    // with its page, where it was. With the workspace in a new window by then, one Undo brings the page back. The
    // commands the keys run, not the keys: background.
    s.test("windows: ⌘W on an emptied workspace closes its window, the other stays; Undo opens it again where it was, then its page; ⇧⌘W and the close light too",
           timeout: 60, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      let env = try ctx.unwrap(first.services.commandSystem?.env, "commands")
      let made = try await ctx.workspace(d, "Emptied window", tree: [("last", [])], urls: [try ctx.fixture("/tab", ["n": "last"])])
      let workspace = try ctx.unwrap(first.library.workspace(withID: try ctx.unwrap(UUID(uuidString: made.ws), "id")), "workspace")
      // The first window on a workspace of its own (made current there), so Undo has no window showing this one.
      let stays = try await ctx.workspace(d, "Stays", tree: [("stay", [])], urls: [try ctx.fixture("/tab", ["n": "stay"])])
      ctx.expect(first.currentWorkspace !== workspace, "the first window shows another workspace")
      let frame = NSRect(x: w.frame.minX + 60, y: w.frame.minY + 40, width: 900, height: 640)
      let second = windows.openWindow(showing: workspace, frame: frame)
      let w2 = try ctx.unwrap(second.window, "second window")
      ctx.onCleanup { if !second.isClosed { w2.close() } }
      try await ctx.env.ensureForeground(w2)
      try await ctx.waitUntil("the second window is the active one", timeout: 3) { windows.active === second }
      await d.e2eSelectTab(id: made["last"])
      try await ctx.waitUntil("the second window shows the page", timeout: 10) { ctx.isDisplayed(d, w2, made["last"]) }
      @MainActor func live() -> Bool { workspace.tabs.contains { !$0.liveState.pendingDeletion } }

      env.run(.doneActivePage, keyboardShortcut: true)
      try await ctx.waitUntil("⌘W is done with the last page", timeout: 4) { !live() }
      ctx.expect(!second.isClosed, "the emptied window stays")
      env.run(.doneActivePage, keyboardShortcut: true, isRepeat: true)
      ctx.expect(!second.isClosed, "a held ⌘W's repeat doesn't close it")
      env.run(.doneActivePage, keyboardShortcut: true)
      try await ctx.waitUntil("a fresh ⌘W closes it", timeout: 4) { second.isClosed && windows.open.count == 1 }
      try await ctx.waitUntil("the first window is the active one", timeout: 4) { windows.active === first }
      ctx.expect(!first.isClosed && first.library.workspaces.contains(workspace), "the first window and the workspace stay")
      ctx.expect(first.currentWorkspace !== workspace, "no window shows it now")

      env.run(.undoLastAction, keyboardShortcut: true)
      try await ctx.waitUntil("Undo opens a window on the workspace", timeout: 4) { windows.window(showing: workspace).map { $0 !== first } == true }
      let back = try ctx.unwrap(windows.window(showing: workspace), "reopened window's state")
      let w3 = try ctx.unwrap(back.window, "reopened window")
      ctx.onCleanup { if !back.isClosed { w3.close() } }
      ctx.expectEqual(w3.frame, frame, "where it was")
      ctx.expect(!live(), "one Undo, one step: the page isn't back yet")
      env.run(.undoLastAction, keyboardShortcut: true)
      try await ctx.waitUntil("a second Undo brings the page back", timeout: 4) { live() }
      try await ctx.waitUntil("it shows in the reopened window", timeout: 10) { ctx.isDisplayed(d, w3, made["last"]) }
      ctx.expectEqual(windows.open.count, 2, "no other window")

      var open = back
      for how in ["⇧⌘W", "the close light"] {
        let closing = open
        let closingWindow = try ctx.unwrap(closing.window, "window (\(how))")
        let closingFrame = closingWindow.frame
        try await ctx.env.ensureForeground(closingWindow)
        try await ctx.waitUntil("its window is the active one (\(how))", timeout: 3) { windows.active === closing }
        if how == "⇧⌘W" { env.run(.closeWindow, keyboardShortcut: true) } else { closingWindow.performClose(nil) }
        try await ctx.waitUntil("\(how) closes it", timeout: 4) { closing.isClosed && windows.open.count == 1 }
        env.run(.undoLastAction, keyboardShortcut: true)
        try await ctx.waitUntil("Undo opens it again (\(how))", timeout: 4) {
          windows.window(showing: workspace).map { $0 !== first } == true
        }
        let again = try ctx.unwrap(windows.window(showing: workspace), "reopened (\(how))")
        let againWindow = try ctx.unwrap(again.window, "reopened window (\(how))")
        ctx.onCleanup { if !again.isClosed { againWindow.close() } }
        ctx.expectEqual(againWindow.frame, closingFrame, "where it was (\(how))")
        try await ctx.waitUntil("with its page (\(how))", timeout: 10) { ctx.isDisplayed(d, againWindow, made["last"]) }
        open = again
      }

      // A page closed, then its window; a new window goes to the workspace: the window's step has nothing to show, so one
      // Undo passes over it and brings the page back.
      let emptied = open
      let emptiedWindow = try ctx.unwrap(emptied.window, "window to empty")
      try await ctx.env.ensureForeground(emptiedWindow)
      try await ctx.waitUntil("it is the active one", timeout: 3) { windows.active === emptied }
      env.run(.doneActivePage, keyboardShortcut: true)
      try await ctx.waitUntil("⌘W is done with its page", timeout: 4) { !live() }
      env.run(.closeWindow, keyboardShortcut: true)
      try await ctx.waitUntil("⇧⌘W closes its window", timeout: 4) { emptied.isClosed && windows.open.count == 1 }
      let fresh = windows.openWindow(showing: workspace, frame: nil)
      let freshWindow = try ctx.unwrap(fresh.window, "new window")
      ctx.onCleanup { if !fresh.isClosed { freshWindow.close() } }
      try await ctx.env.ensureForeground(freshWindow)
      try await ctx.waitUntil("a new window on the workspace is the active one", timeout: 3) { windows.active === fresh }
      env.run(.undoLastAction, keyboardShortcut: true)
      try await ctx.waitUntil("one Undo brings the page back", timeout: 4) { live() }
      try await ctx.waitUntil("in the new window", timeout: 10) { ctx.isDisplayed(d, freshWindow, made["last"]) }
      ctx.expectEqual(windows.open.count, 2, "no other window opens")
      open = fresh

      // Dew's own close (an account switch's `close()`) asks nothing and adds no Undo step.
      let steps = first.undoStack.actions.count
      let last = open
      try ctx.unwrap(last.window, "last reopened window").close()
      try await ctx.waitUntil("Dew's own close closes it", timeout: 4) { last.isClosed && windows.open.count == 1 }
      ctx.expectEqual(first.undoStack.actions.count, steps, "no Undo step for Dew's own close")
      ctx.expect(ctx.tab(d, stays["stay"]) != nil && first.currentWorkspace?.id.uuidString == stays.ws,
                 "the first window keeps its workspace and page")
    }

    s.test("windows: picking a workspace another window shows brings that window forward; this one keeps its own", timeout: 60,
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.classicSidebarOn()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let first = try ctx.unwrap(delegate.appState, "app state")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      let a = try await ctx.workspace(d, "Forward A", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let b = try await ctx.workspace(d, "Forward B", tree: [("b", [])], urls: [try ctx.fixture("/nav/b.html")])
      let workspaceA = try ctx.unwrap(first.library.workspaces.first { $0.id.uuidString == a.ws }, "workspace A")
      let workspaceB = try ctx.unwrap(first.library.workspaces.first { $0.id.uuidString == b.ws }, "workspace B")
      await d.e2eSelectWorkspace(id: a.ws)
      _ = try await ctx.readyBrowser(d, w, a["a"])

      // A second window on B.
      first.openNewWindow()
      try await ctx.waitUntil("a second window opens", timeout: 4) { windows.open.count == 2 && windows.active !== first }
      let second = try ctx.unwrap(windows.active, "second window's state")
      let w2 = try ctx.unwrap(second.window, "second window")
      ctx.onCleanup { if !second.isClosed { w2.close() } }
      try await ctx.env.ensureForeground(w2)
      await d.e2eSelectWorkspace(id: b.ws)
      try await ctx.waitUntil("the second window shows B", timeout: 10) { ctx.isDisplayed(d, w2, b["b"]) }

      // Back in the first window, a click on B's tile (pressed in: another window shows it) brings the second window forward.
      try await ctx.env.ensureForeground(w)
      try await ctx.waitUntil("the first window is active", timeout: 3) { windows.active === first }
      let tile = await ctx.revealInWorkspaceColumn(d, w) { d.e2eWorkspaceTileFrame(workspaceID: b.ws) }
      let frame = try ctx.unwrap(tile.frame, "B's tile in the first window")
      ctx.capture(w, "windows-first-with-b-elsewhere")
      await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
      try await ctx.waitUntil("the second window comes forward, active and key", timeout: 4) {
        windows.active === second && w2.isKeyWindow
      }
      ctx.expect(first.currentWorkspace === workspaceA, "the first window keeps A")
      ctx.expect(second.currentWorkspace === workspaceB, "the second window shows B")
      ctx.expect(first.library.currentWorkspace === workspaceB, "the library's current workspace is the active window's")
      ctx.expect(d.e2eBrowser(tabID: a["a"])?.view.window === w, "A's page stays in the first window")
      ctx.expect(ctx.isDisplayed(d, w2, b["b"]), "B's page stays in the second window")
    }

    // File › New Window with every workspace shown opens on Quick when no window shows it. Quick is a tile in
    // every window, the first of Dew's own (on the left), and "+" stays "+".
    s.test("windows: a new window on Quick; every window draws Quick first of Dew's own and keeps its \"+\"", timeout: 60,
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      let a = try await ctx.workspace(d, "Plus A", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      await d.e2eSelectWorkspace(id: a.ws)
      _ = try await ctx.readyBrowser(d, w, a["a"])
      try await ctx.waitUntil("the first window has its \"+\"", timeout: 3) { first.sidebar.dropFrames.newWorkspaceButton != nil }
      let quick = try ctx.unwrap(first.library.workspaces.first(where: \.isQuick), "Quick, made at launch")
      let workspaceCount = first.library.workspaces.count
      ctx.capture(w, "windows-plus-first-before-new-window")

      // What New Window does when no workspace is free (the profile here may have one free, so its branch is taken by
      // hand): a window on Quick, a New Page there.
      let second = windows.openWindow(showing: quick, frame: nil)
      second.newPage(inSide: false)
      let w2 = try ctx.unwrap(second.window, "second window")
      ctx.onCleanup { if !second.isClosed { w2.close() } }
      try await ctx.waitUntil("the second window is the active one, on Quick", timeout: 4) {
        windows.active === second && second.currentWorkspace === quick
      }
      ctx.expectEqual(first.library.workspaces.count, workspaceCount, "no workspace made for the window")

      // Both windows draw Quick, the first of Dew's own, and keep "+"; ⌘ numbers reach it from both.
      for (name, app) in [("first", first), ("second", second)] {
        ctx.expect(app.drawnWorkspaces.first(where: \.isSpecial) === quick, "Quick is the first of Dew's own", name)
        ctx.expect(app.numberedWorkspaceIDs.contains(quick.id), "⌘ numbers reach Quick", name)
      }
      try await ctx.waitUntil("each window keeps its \"+\"", timeout: 4) {
        first.sidebar.dropFrames.newWorkspaceButton != nil && second.sidebar.dropFrames.newWorkspaceButton != nil
      }
      if second.workspaceRow.isOn { ctx.expect(E2EViewFrames.frame("sidebar.create", in: w2) != nil, "the corner \"+\" with its menu stays") }
      await ctx.sleep(0.3)
      ctx.capture(w, "windows-plus-first-after-new-window")
      ctx.capture(w2, "windows-plus-new-window")

      // The second window closed with Quick's New Page unused: Quick stays.
      w2.close()
      try await ctx.waitUntil("the second window closes", timeout: 4) { second.isClosed }
      ctx.expect(first.library.workspaces.contains(quick), "Quick stays when its window closes")
      ctx.expect(!quick.tabs.contains(where: \.isFreshNewPage), "its unused New Page goes")
    }

    // The fresh side New Page a closing window leaves behind went, and closed the split screen of
    // the window that became active.
    s.test("windows: closing a window with a fresh side New Page keeps the other window's split screen", timeout: 60,
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      let a = try await ctx.workspace(d, "Split A", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let b = try await ctx.workspace(d, "Split B", tree: [("b", [])], urls: [try ctx.fixture("/nav/b.html")])
      let workspaceA = try ctx.unwrap(first.library.workspaces.first { $0.id.uuidString == a.ws }, "workspace A")
      let workspaceB = try ctx.unwrap(first.library.workspaces.first { $0.id.uuidString == b.ws }, "workspace B")
      await d.e2eSelectWorkspace(id: a.ws)
      _ = try await ctx.readyBrowser(d, w, a["a"])
      let side = try ctx.unwrap(first.actions.createTab(in: workspaceA, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                        displayInSideView: true), "A's side page")
      try await ctx.waitUntil("A's split screen shows its side page", timeout: 10) {
        first.rightPanel.showing && d.e2eBrowser(tabID: side.id.uuidString)?.view.window === w
      }

      first.openNewWindow()
      try await ctx.waitUntil("a second window opens", timeout: 4) { windows.open.count == 2 && windows.active !== first }
      let second = try ctx.unwrap(windows.active, "second window's state")
      let w2 = try ctx.unwrap(second.window, "second window")
      ctx.onCleanup { if !second.isClosed { w2.close() } }
      try await ctx.env.ensureForeground(w2)
      await d.e2eSelectWorkspace(id: b.ws)
      try await ctx.waitUntil("the second window shows B", timeout: 10) { ctx.isDisplayed(d, w2, b["b"]) }
      let fresh = try ctx.unwrap(second.actions.newPage(inSide: true, in: workspaceB, openCommandBar: false), "B's side New Page")
      try await ctx.waitUntil("the second window's split screen shows the New Page", timeout: 4) {
        second.rightPanel.showing && workspaceB.secondaryTab === fresh
      }
      ctx.expect(first.rightPanel.showing, "the first window's split screen is still open")

      windows.close(second)
      try await ctx.waitUntil("the second window closes", timeout: 4) { windows.open.count == 1 && second.isClosed }
      try await ctx.waitUntil("the first window is active again", timeout: 4) { windows.active === first }
      ctx.expect(!workspaceB.tabs.contains { $0 === fresh && !$0.liveState.pendingDeletion }, "B's fresh side New Page went")
      ctx.expect(first.rightPanel.showing && workspaceA.secondaryTab === side, "the first window's split screen is still open on A's side page")
    }

    // "Current workspace only" counted the windows' workspaces only when a page loaded or a window
    // switched workspace, not when a window opened or closed.
    s.test("windows: notifications from the current workspace only: a page another window shows isn't muted, and is again once it closes",
           timeout: 60, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      let saved = first.notificationSetting
      ctx.onCleanup { first.notificationSetting = saved }
      let a = try await ctx.workspace(d, "Mute A", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let b = try await ctx.workspace(d, "Mute B", tree: [("b", [])], urls: [try ctx.fixture("/nav/b.html")])
      let workspaceB = try ctx.unwrap(first.library.workspaces.first { $0.id.uuidString == b.ws }, "workspace B")
      await d.e2eSelectWorkspace(id: b.ws)
      let pageB = try await ctx.readyBrowser(d, w, b["b"])
      await d.e2eSelectWorkspace(id: a.ws)
      _ = try await ctx.readyBrowser(d, w, a["a"])
      first.notificationSetting = .currentWorkspace
      @MainActor func muted() async -> Bool { (try? await pageB.evaluateJavaScript("window.__dewNotificationsMuted === true")) == "true" }
      try await ctx.waitUntil("B's page, in no window, is muted", timeout: 3) { await muted() }

      let second = windows.openWindow(showing: workspaceB, frame: NSRect(x: w.frame.minX + 60, y: w.frame.minY + 40, width: 900, height: 640))
      let w2 = try ctx.unwrap(second.window, "second window")
      ctx.onCleanup { if !second.isClosed { w2.close() } }
      try await ctx.waitUntil("B's page shows in the second window", timeout: 10) { d.e2eBrowser(tabID: b["b"])?.view.window === w2 }
      try await ctx.waitUntil("shown in the second window, B's page isn't muted", timeout: 3) { await !muted() }

      windows.close(second)
      try await ctx.waitUntil("the second window closes", timeout: 4) { windows.open.count == 1 && second.isClosed }
      try await ctx.waitUntil("in no window again, B's page is muted", timeout: 3) { await muted() }
    }

    // A launch that asked for sign-in (or onboarding) never opened the saved windows.
    s.test("windows: the saved windows wait for sign-in, then open behind the first", timeout: 40,
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      let defaults = first.services.defaults
      let current = try ctx.unwrap(first.currentWorkspace, "first window's workspace")
      let workspace = first.actions.createWorkspace(title: "E2E Window After Sign-in", icon: "🔑", goTo: false)
      let page = try ctx.unwrap(first.actions.createTab(in: workspace, url: try ctx.fixture("/nav/b.html"), switchToTab: false), "its page")
      first.actions.setPrimary(page, in: workspace)
      let savedList = defaults.data(forKey: BrowserWindows.savedWindowsKey)
      let oldGate = first.enforcesAccountGate
      ctx.onCleanup {
        first.enforcesAccountGate = oldGate
        for app in windows.open where app !== first { app.window?.close() }
        if let savedList { defaults.set(savedList, forKey: BrowserWindows.savedWindowsKey) } else { defaults.removeObject(forKey: BrowserWindows.savedWindowsKey) }
      }
      let list = [BrowserWindows.SavedWindow(frame: NSStringFromRect(w.frame), workspaceID: current.id),
                  BrowserWindows.SavedWindow(frame: NSStringFromRect(NSRect(x: w.frame.minX + 60, y: w.frame.minY + 40, width: 900, height: 640)),
                                             workspaceID: workspace.id)]
      defaults.set(try JSONEncoder().encode(list), forKey: BrowserWindows.savedWindowsKey)

      first.enforcesAccountGate = true
      guard first.requiresSignIn else { try ctx.skip("signed in: there is no sign-in to wait for") }
      windows.restoreSavedWindows()
      await ctx.sleep(0.5)
      ctx.expectEqual(windows.open.count, 1, "asking for sign-in: the saved window doesn't open yet")

      // Signing in lifts the gate.
      first.enforcesAccountGate = false
      try await ctx.waitUntil("signed in, the saved window opens", timeout: 5) { windows.open.contains { $0.currentWorkspace === workspace } }
      let restored = try ctx.unwrap(windows.open.first { $0.currentWorkspace === workspace }, "restored window")
      ctx.expect(restored !== first && windows.active === first, "behind the first window, which stays active")
      try await ctx.waitUntil("its page shows there", timeout: 10) { d.e2eBrowser(tabID: page.id.uuidString)?.view.window === restored.window }
    }

    // The override key held while another window became active left the first one's sidebar
    // peeking, and the key still held must keep working in the new one.
    s.test("windows: a held override key goes with the active window", timeout: 40, requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      let env = try ctx.unwrap(first.commandSystem?.env, "command environment")
      first.openNewWindow()
      try await ctx.waitUntil("a second window opens", timeout: 4) { windows.open.count == 2 && windows.active !== first }
      let second = try ctx.unwrap(windows.active, "second window's state")
      let w2 = try ctx.unwrap(second.window, "second window")
      ctx.onCleanup { if !second.isClosed { w2.close() } }
      try await ctx.env.ensureForeground(w)
      try await ctx.waitUntil("the first window is active", timeout: 3) { windows.active === first }
      // The override key's peek turns the sidebar floating: put back its whole layout (floating too), not only whether it
      // shows. Left floating, it hid once the pointer left it, under every later test of a split run's foreground part.
      let sidebar = first.layout.showLeftPanel, sidebarLayout = E2ESidebarLayout(first.layout)
      ctx.onCleanup { env.setOverrideMode(false); sidebarLayout.restore(first.layout); first.layout.showLeftPanel = sidebar }
      first.layout.showLeftPanel = false

      env.setOverrideMode(true)
      let peeked = await ctx.poll(timeout: 1) { first.layout.showLeftPanel }
      ctx.log("held in the first window: its sidebar \(peeked ? "peeks" : "doesn't peek (shortcut mode)")")
      try await ctx.env.ensureForeground(w2)
      try await ctx.waitUntil("the second window is active", timeout: 3) { windows.active === second }
      ctx.expect(!first.focus.overrideMode && !first.layout.showLeftPanel, "the first window's peek ended, its sidebar hidden again")
      ctx.expect(env.keyboard.overrideMode && second.focus.overrideMode, "still held: the second window has it")
      env.setOverrideMode(false)
      ctx.expect(!second.focus.overrideMode, "released in the second window")
    }

    // A favorite open in one window lit its tile in every window showing its set, and
    // stayed open there when its workspace went to another profile from another window.
    s.test("windows: an applet open in another window is lit there only, and closes there when its workspace changes profile",
           timeout: 60, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      Self.isolatePrivateFavoriteFixtures(ctx, first)
      let before = Set(first.library.allFavorites.map(\.id))
      ctx.onCleanup { Self.removeFavorites(first, except: before) }
      let a = try await ctx.workspace(d, "Applet A", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let y = try await ctx.workspace(d, "Applet Y", tree: [("y", [])], urls: [try ctx.fixture("/nav/b.html")])
      let workspaceY = try ctx.unwrap(first.library.workspaces.first { $0.id.uuidString == y.ws }, "workspace Y")
      await d.e2eSelectWorkspace(id: a.ws)
      _ = try await ctx.readyBrowser(d, w, a["a"])

      first.openNewWindow()
      try await ctx.waitUntil("a second window opens", timeout: 4) { windows.open.count == 2 && windows.active !== first }
      let second = try ctx.unwrap(windows.active, "second window's state")
      let w2 = try ctx.unwrap(second.window, "second window")
      ctx.onCleanup { if !second.isClosed { w2.close() } }
      try await ctx.env.ensureForeground(w2)
      await d.e2eSelectWorkspace(id: y.ws)
      try await ctx.waitUntil("the second window shows Y", timeout: 10) { ctx.isDisplayed(d, w2, y["y"]) }
      try ctx.require(second.actions.favoritePlacesLeft >= 1, "a free applet place")
      let favorite = try ctx.unwrap(second.actions.addFavorite(url: try ctx.fixture("/tab", ["n": "91"])), "applet")
      try await ctx.waitUntil("the applet opens in the second window", timeout: 10) {
        second.activeFavorite === favorite && ctx.isDisplayed(d, w2, favorite.id.uuidString)
      }
      ctx.expect(first.activeFavorite == nil, "not open in the first window")
      // A and Y show the same set: its tile isn't lit in the first window's sidebar (checked by eye), though the library's
      // open favorite, the active window's, is this one.
      await ctx.sleep(0.3)
      ctx.capture(w, "windows-applet-tile-first-not-lit")

      try await ctx.env.ensureForeground(w)
      try await ctx.waitUntil("the first window is active", timeout: 3) { windows.active === first }
      ctx.expect(second.activeFavorite === favorite && first.activeFavorite == nil, "still open in the second window only")

      // From the first window, Y goes to another profile: the favorite isn't in Y's set any more.
      let profile = first.actions.createProfile(name: "E2E Windows \(Int.random(in: 1000...9999))")
      ctx.onCleanup { first.actions.deleteProfile(profile.id) }
      first.actions.setProfile(profile.id, for: workspaceY)
      try await ctx.waitUntil("the second window's applet closes", timeout: 5) { second.activeFavorite == nil }
      // Not the active window: its page's view, not the active tab.
      try await ctx.waitUntil("Y's page shows there again", timeout: 10) {
        d.e2eBrowser(tabID: y["y"]).map { $0.view.window === w2 && !$0.view.isHiddenOrHasHiddenAncestor } ?? false
      }
    }

    // With a mini-window key, a right-click in a window that wasn't the active one didn't make it
    // active, so what its menu did went to the active one (the row menu's "Shift to Split screen" opened the split screen
    // there). The page's menu item here ("Open Link as Subpage") activates no window by itself.
    s.test("windows: with a mini-window key, a right-click in another window makes that window the active one", timeout: 60,
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      let a = try await ctx.workspace(d, "Menu A", tree: [("a", []), ("pop", [])],
                                      urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/c.html")])
      let b = try await ctx.workspace(d, "Menu B", tree: [("b", [])], urls: [try ctx.fixture("/nav/b.html")])
      let workspaceB = try ctx.unwrap(first.library.workspaces.first { $0.id.uuidString == b.ws }, "workspace B")
      await d.e2eSelectWorkspace(id: a.ws)

      first.openNewWindow()
      try await ctx.waitUntil("a second window opens", timeout: 4) { windows.open.count == 2 && windows.active !== first }
      let second = try ctx.unwrap(windows.active, "second window's state")
      let w2 = try ctx.unwrap(second.window, "second window")
      ctx.onCleanup { if !second.isClosed { w2.close() } }
      try await ctx.env.ensureForeground(w2)
      await d.e2eSelectWorkspace(id: b.ws)
      let page = try await ctx.readyBrowser(d, w2, b["b"], fixtureReady: false)
      try await ctx.loadFixture(page, "/tabs/menu.html")

      // The first window active, then a mini-window of one of its pages is key.
      try await ctx.env.ensureForeground(w)
      try await ctx.waitUntil("the first window is active", timeout: 3) { windows.active === first }
      let pop = try ctx.unwrap(first.library.tab(withID: try ctx.unwrap(UUID(uuidString: a["pop"]), "pop id")), "page to pop out")
      first.effects.openMiniWindows(for: [pop])
      ctx.onCleanup { first.services.miniWindows.close(tabID: pop.id) }
      try await ctx.waitUntil("its mini-window is key", timeout: 5) {
        NSApp.keyWindow.map { !($0 is MainWindow) && $0.isVisible } == true && first.services.miniWindows.isOpen(pop)
      }

      let subpages = workspaceB.tabs.count
      DewEngineBootstrap.testAutoSelectNextContextMenu(page, title: "Open Link as Subpage")
      await E2EInput.click(at: try await ctx.windowPoint(for: "#link", handle: page), in: w2, button: .right)
      try await ctx.waitUntil("the menu's subpage opens in B", timeout: 5) { workspaceB.tabs.count > subpages }
      ctx.expect(windows.active === second && w2.isKeyWindow, "the right-click made the second window key and active")
      ctx.expect(first.currentWorkspace?.id.uuidString == a.ws && second.currentWorkspace === workspaceB, "each window keeps its workspace")
    }

    // Found: File › Close Window with a mini-window in front closed the browser window behind it (with one
    // browser window, every window: Dew quit), and ⇧⌘W there did nothing. Two browser windows here, so that bug
    // fails the test without quitting the run.
    s.test("windows: Close Window in a mini-window, from the menu or ⇧⌘W, closes that mini-window, its page kept, and leaves the browser windows",
           timeout: 60, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      let a = try await ctx.workspace(d, "Close mini", tree: [("a", []), ("pop", [])],
                                      urls: [try ctx.fixture("/tab", ["n": "71"]), try ctx.fixture("/tab", ["n": "72"])])
      await d.e2eSelectWorkspace(id: a.ws)
      first.openNewWindow()
      try await ctx.waitUntil("a second window opens", timeout: 4) { windows.open.count == 2 && windows.active !== first }
      let second = try ctx.unwrap(windows.active, "second window's state")
      let w2 = try ctx.unwrap(second.window, "second window")
      ctx.onCleanup { if !second.isClosed { w2.close() } }
      try await ctx.env.ensureForeground(w)
      try await ctx.waitUntil("the first window is active", timeout: 3) { windows.active === first }

      let pop = try ctx.unwrap(first.library.tab(withID: try ctx.unwrap(UUID(uuidString: a["pop"]), "pop id")), "page to pop out")
      ctx.onCleanup { first.services.miniWindows.close(tabID: pop.id) }
      let closeItem = try ctx.unwrap(Self.menuItem(representing: CommandID.closeWindow.rawValue), "File › Close Window")
      for how in ["the menu", "⇧⌘W"] {
        first.effects.openMiniWindows(for: [pop])
        try await ctx.waitUntil("its mini-window is open (\(how))", timeout: 5) { d.e2eMiniWindow(tabID: a["pop"]) != nil }
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: a["pop"]), "mini-window")
        try await ctx.env.ensureForeground(mini)
        try await ctx.waitUntil("the mini-window is key (\(how))", timeout: 3) { mini.isKeyWindow }
        if how == "the menu" {
          let menu = try ctx.unwrap(closeItem.menu, "its menu")
          menu.performActionForItem(at: menu.index(of: closeItem))
        } else {
          await E2EInput.press("w", modifiers: [.command, .shift], in: mini)
        }
        let closed = await ctx.poll(timeout: 3) { !first.services.miniWindows.isOpen(pop) }
        ctx.expect(closed, "\(how) closes the mini-window")
        ctx.expect(!first.isClosed && !second.isClosed, "\(how) leaves both browser windows open")
        ctx.expect(first.library.tab(withID: pop.id) != nil, "its page stays in its workspace (\(how))")
        guard closed, !first.isClosed, !second.isClosed else { return }
      }
    }

    // Found: ⌥⌘J did nothing (the page's own ⌥⌘J is Chrome's command, which the engine blocks). Show
    // console opens DevTools on its Console; an open one (⌥⌘I's, on Elements) comes forward in the same window, on its
    // panel, as in Chrome (Chromium picks the panel only when DevTools opens). The captures show the panel each time.
    s.test("windows: Show console (⌥⌘J) opens DevTools for the page you're on, on its Console", timeout: 90,
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "commands")
      let a = try await ctx.workspace(d, "Console", tree: [("page", [])], urls: [try ctx.fixture("/tab", ["n": "75"])])
      await d.e2eSelectWorkspace(id: a.ws)
      try await ctx.clickRow(d, w, a["page"])
      let page = try await ctx.readyBrowser(d, w, a["page"])
      // DevTools in a window of its own (an engine that docks it would put it beside the page: patch 0057).
      DewEngineBootstrap.setDevToolsDockSide(page, "undocked")
      ctx.expect(env.shortcuts.shortcuts(for: .showConsoleMain).contains(Shortcut("j", [.command, .option])), "⌥⌘J is Show console")
      let before = Set(NSApp.windows.map(ObjectIdentifier.init))
      @MainActor func devToolsWindows() -> [NSWindow] {
        NSApp.windows.filter { !before.contains(ObjectIdentifier($0)) && $0.isVisible && $0.frame.width > 200 }
      }
      @MainActor func opens(_ command: CommandID, _ what: String) async throws -> NSWindow {
        env.run(command)
        try await ctx.waitUntil(what, timeout: 10, poll: 0.1) { devToolsWindows().count == 1 }
        let window = devToolsWindows()[0]
        ctx.onCleanup { if window.isVisible { window.close() } }
        await ctx.sleep(2)   // its front end loads and shows its panel
        return window
      }

      // Open on ⌥⌘I's panel (Elements on a fresh profile), then ⌥⌘J: the same window comes forward, no second one.
      let inspector = try await opens(.showInspectorMain, "⌥⌘I opens DevTools")
      try await ctx.env.ensureForeground(inspector)
      ctx.capture(inspector, "devtools-1-inspector")
      // Keys typed in DevTools' window are its own: the pipeline runs no Dew shortcut in a window it doesn't own.
      ctx.expectEqual(app.commandSystem?.resolver.snapshot(for: inspector).window, .other(htmlFullscreenTabID: nil),
                      "DevTools' window is one Dew passes keys through in")
      try await ctx.env.ensureForeground(w)
      env.run(.showConsoleMain)
      await ctx.sleep(1.5)
      ctx.expect(devToolsWindows().count == 1 && inspector.isVisible, "⌥⌘J brings the open DevTools forward, no second window")
      try await ctx.env.ensureForeground(inspector)   // a window behind doesn't repaint: the capture shows what it shows now
      await ctx.sleep(1)
      ctx.capture(inspector, "devtools-2-open-window-after-cmd-opt-j")

      // Closed, ⌥⌘J opens it on Console, though DevTools last showed Elements (it reopens on its last panel otherwise).
      inspector.close()
      try await ctx.waitUntil("DevTools closes", timeout: 5, poll: 0.1) { devToolsWindows().isEmpty }
      let console = try await opens(.showConsoleMain, "⌥⌘J opens DevTools")
      ctx.capture(console, "devtools-3-console-opened")
    }

    // Found: File › Close Window clicked with DevTools or a page's full-screen video in front closed the browser
    // window behind it (⇧⌘W there already closed the window in front). Two browser windows, as above.
    s.test("windows: Close Window from the menu in DevTools or a page's full-screen video window closes that window and leaves the browser windows",
           timeout: 90, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      let a = try await ctx.workspace(d, "Close other", tree: [("tools", []), ("video", [])],
                                      urls: [try ctx.fixture("/tab", ["n": "73"]), try ctx.fixture("/tab", ["n": "74"])])
      await d.e2eSelectWorkspace(id: a.ws)
      first.openNewWindow()
      try await ctx.waitUntil("a second window opens", timeout: 4) { windows.open.count == 2 && windows.active !== first }
      let second = try ctx.unwrap(windows.active, "second window's state")
      let w2 = try ctx.unwrap(second.window, "second window")
      ctx.onCleanup { if !second.isClosed { w2.close() } }
      try await ctx.env.ensureForeground(w)
      try await ctx.waitUntil("the first window is active", timeout: 3) { windows.active === first }
      let closeItem = try ctx.unwrap(Self.menuItem(representing: CommandID.closeWindow.rawValue), "File › Close Window")
      let menu = try ctx.unwrap(closeItem.menu, "its menu")

      // DevTools, in a window of its own (how Dew opens it).
      try await ctx.clickRow(d, w, a["tools"])
      let tools = try await ctx.readyBrowser(d, w, a["tools"])
      DewEngineBootstrap.setDevToolsDockSide(tools, "undocked")   // its own window, with an engine that docks it too
      let before = Set(NSApp.windows.map(ObjectIdentifier.init))
      tools.showDevTools()
      var found: NSWindow?
      try await ctx.waitUntil("a DevTools window opens", timeout: 10, poll: 0.1) {
        found = NSApp.windows.first { !before.contains(ObjectIdentifier($0)) && $0.isVisible && $0.frame.width > 200 }
        return found != nil
      }
      let devTools = try ctx.unwrap(found, "the DevTools window")
      ctx.onCleanup { if devTools.isVisible { devTools.close() } }
      try await ctx.env.ensureForeground(devTools)
      try await ctx.waitUntil("the DevTools window is key", timeout: 3) { devTools.isKeyWindow }
      menu.performActionForItem(at: menu.index(of: closeItem))
      let devToolsClosed = await ctx.poll(timeout: 5) { !devTools.isVisible }
      ctx.expect(devToolsClosed, "the menu closes the DevTools window")
      ctx.expect(!first.isClosed && !second.isClosed, "the menu in DevTools leaves both browser windows open")
      guard devToolsClosed, !first.isClosed, !second.isClosed else { return }

      // A page's full-screen video window.
      try await ctx.env.ensureForeground(w)
      try await ctx.clickRow(d, w, a["video"])
      let video = try await ctx.readyBrowser(d, w, a["video"], fixtureReady: false)
      let fw = try await ctx.enterHTMLFullscreen(d, w, a["video"], video)
      var videoClosed = false
      let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: fw, queue: .main) { _ in
        MainActor.assumeIsolated { videoClosed = true }
      }
      ctx.onCleanup { NotificationCenter.default.removeObserver(observer) }
      try await ctx.waitUntil("the video window is key", timeout: 3) { fw.isKeyWindow }
      menu.performActionForItem(at: menu.index(of: closeItem))
      let left = await ctx.poll(timeout: 6) { videoClosed && !video.state.isFullscreen }
      ctx.expect(left, "the menu closes the video window and the page leaves full screen")
      ctx.expect(!first.isClosed && !second.isClosed, "the menu in the video window leaves both browser windows open")
      guard left, !first.isClosed else { return }
      try await ctx.waitUntil("the page is back in the browser window", timeout: 5) { video.view.window === w }
      try await ctx.env.ensureForeground(w)
    }

    // A window made active in full screen left the next launch's first window the previous window's
    // frame to come out of full screen to.
    s.test("windows: a full-screen window made active is the next launch's frame out of full screen", timeout: 60,
           requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      let defaults = first.services.defaults
      let savedFrame = defaults.string(forKey: MainWindowController.frameKey)
      let savedFullScreen = defaults.object(forKey: MainWindowController.fullScreenKey)
      first.openNewWindow()
      try await ctx.waitUntil("a second window opens", timeout: 4) { windows.open.count == 2 && windows.active !== first }
      let second = try ctx.unwrap(windows.active, "second window's state")
      let w2 = try ctx.unwrap(second.window, "second window")
      ctx.onCleanup {
        if w2.styleMask.contains(.fullScreen) { w2.toggleFullScreen(nil); await ctx.sleep(1.5) }
        if !second.isClosed { w2.close() }
        if let savedFrame { defaults.set(savedFrame, forKey: MainWindowController.frameKey) }
        defaults.set(savedFullScreen, forKey: MainWindowController.fullScreenKey)
      }
      w2.setFrame(NSRect(x: w.frame.minX + 60, y: w.frame.minY + 40, width: 900, height: 640), display: true)
      let windowed = try ctx.unwrap(windows.controller(of: second)?.windowedFrame, "its frame")
      try ctx.require(windowed != w.frame, "the two windows' frames differ", NSStringFromRect(windowed))
      w2.toggleFullScreen(nil)
      try await ctx.waitUntil("the second window is in full screen", timeout: 8) { w2.styleMask.contains(.fullScreen) }
      await ctx.sleep(1.5)

      windows.bringForward(first)
      try await ctx.waitUntil("the first window is active", timeout: 5) { windows.active === first }
      ctx.expectEqual(defaults.string(forKey: MainWindowController.frameKey), NSStringFromRect(w.frame), "the first window's frame")
      windows.bringForward(second)
      try await ctx.waitUntil("the full-screen window is active again", timeout: 5) { windows.active === second }
      ctx.expectEqual(defaults.string(forKey: MainWindowController.frameKey), NSStringFromRect(windowed),
                      "its frame out of full screen, not the first window's")
    }
  }

  /// Relaunch phase 1 (`persist-write`, before the burst test, which records the tree last and quits at once): a second
  /// window on a workspace of its own, open at quit; the first window is the active one again. Each window has its own
  /// layout: the first a docked 300 pt sidebar and its right panel closed, the second a hidden
  /// floating sidebar and its panel open on Downloads.
  func addWindowsPersistWriteTest(_ s: E2ESuite) {
    s.test("windows: a second window on its own workspace is open at quit", requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((d as? E2EShellAdapter)?.app, "app")
      let windows = try ctx.unwrap(app.services.windows, "windows")
      let current = try ctx.unwrap(app.currentWorkspace, "first window's workspace")
      let workspace = app.actions.createWorkspace(title: "E2E Persist Window", icon: "🪟", goTo: false)
      let page = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/b.html"), switchToTab: false), "its page")
      app.actions.setPrimary(page, in: workspace)
      // The first window's layout: docked at 300 pt, its panel closed (the second one opens with it, then changes its own).
      app.layout.leftPanelFloatingEnabled = false
      app.layout.leftPanelWidth = 300
      app.rightPanel.showing = false
      // Wide enough not to be a small window (1,000 pt), which would hide its sidebar on its own.
      let frame = NSRect(x: w.frame.minX + 60, y: w.frame.minY + 40, width: 1100, height: 680)
      let second = windows.openWindow(showing: workspace, frame: frame)
      let w2 = try ctx.unwrap(second.window, "second window")
      ctx.env.registerOwnWindow(w2)
      ctx.keptOpenWindows.append(second)  // open at quit: the runner leaves it (`E2ELeftoverWindows`)
      try await ctx.waitUntil("the second window shows its page", timeout: 10) { ctx.isDisplayed(d, w2, page.id.uuidString) }
      ctx.expect(!second.rightPanel.showing && second.layout.showLeftPanel && !second.layout.leftPanelFloatingEnabled,
                 "a new window starts with the active window's sidebar, its panel closed")
      second.layout.leftPanelWidth = 0
      second.rightPanel.sideViewType = .downloadManager
      second.rightPanel.showing = true
      try await ctx.waitUntil("the second window's panel opens on Downloads", timeout: 3) {
        second.rightPanel.width >= RightPanelState.minWidth
      }
      try await ctx.env.ensureForeground(w)
      try await ctx.waitUntil("the first window is active again", timeout: 3) { windows.active === app }
      ctx.expect(app.library.currentWorkspace === current, "the library's current workspace is the first window's")
      ctx.expect(app.layout.showLeftPanel && app.layout.leftPanelWidth == 300 && !app.rightPanel.showing,
                 "the first window keeps its own layout")
      let savedFrame = try ctx.unwrap(windows.controller(of: second)?.windowedFrame, "second window's frame")
      try ctx.persistExpected(["windowWorkspace": workspace.id.uuidString, "windowFrame": NSStringFromRect(savedFrame)])
      ctx.log("second window on \(workspace.displayTitle) at \(NSStringFromRect(savedFrame)), left open for the quit")
    }
  }

  /// Relaunch phase 2 (`persist-verify`, last): the second window is back on its workspace and frame, behind the first,
  /// which is active on the current workspace, and each window is back with its own layout. Closed afterwards (the next
  /// launch has one window).
  func addWindowsPersistVerifyTest(_ s: E2ESuite) {
    s.test("windows: the second window comes back on its workspace, behind the first", requires: [.shellDriver, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((d as? E2EShellAdapter)?.app, "app")
      let windows = try ctx.unwrap(app.services.windows, "windows")
      let exp = ctx.persistedExpected()
      let workspaceID = try ctx.unwrap(exp["windowWorkspace"], "phase-1 record (did persist-write run on this profile?)")
      try await ctx.waitUntil("two windows", timeout: 5) { windows.open.count == 2 }
      let second = try ctx.unwrap(windows.open.first { $0 !== app }, "second window's state")
      let w2 = try ctx.unwrap(second.window, "second window")
      ctx.onCleanup { if !second.isClosed { w2.close() } }
      ctx.expectEqual(second.currentWorkspace?.id.uuidString, workspaceID, "the second window shows its workspace again")
      ctx.expect(app.currentWorkspace === app.library.currentWorkspace, "the first window shows the library's current workspace")
      ctx.expect(windows.active === app && w.isKeyWindow, "the first window is the active one")
      ctx.expect(app.layout.showLeftPanel && !app.layout.leftPanelFloatingEnabled, "the first window's sidebar is docked, as it was",
                 "shown \(app.layout.showLeftPanel), floating \(app.layout.leftPanelFloatingEnabled)")
      ctx.expectEqual(app.layout.leftPanelWidth, 300, "at its own width")
      ctx.expect(!app.rightPanel.showing, "the first window's panel is closed, as it was")
      ctx.expect(!second.layout.showLeftPanel && second.layout.leftPanelFloatingEnabled,
                 "the second window's sidebar is hidden and floating, as it was",
                 "shown \(second.layout.showLeftPanel), floating \(second.layout.leftPanelFloatingEnabled)")
      ctx.expect(second.rightPanel.showing, "the second window's panel is open, as it was")
      ctx.expectEqual(second.rightPanel.sideViewType, .downloadManager, "on Downloads")
      ctx.expect(w2.isVisible, "the second window is on screen")
      if let saved = exp["windowFrame"].map(NSRectFromString), let restored = windows.controller(of: second)?.windowedFrame {
        let close = abs(saved.minX - restored.minX) <= 1 && abs(saved.minY - restored.minY) <= 1
          && abs(saved.width - restored.width) <= 1 && abs(saved.height - restored.height) <= 1
        ctx.expect(close, "where it was", "\(NSStringFromRect(saved)) → \(NSStringFromRect(restored))")
      }
      if let page = second.currentWorkspace?.primaryTab {
        try await ctx.waitUntil("its page shows there", timeout: 10) { d.e2eBrowser(tabID: page.id.uuidString)?.view.window === w2 }
      }
      ctx.capture(w, "windows-restored-first")
      ctx.capture(w2, "windows-restored-second")
    }
  }

  /// The menu bar's item running a Dew command (`MenuBarBuilder`: its id in `representedObject`).
  @MainActor static func menuItem(representing raw: String) -> NSMenuItem? {
    func find(_ menu: NSMenu) -> NSMenuItem? {
      for item in menu.items {
        if item.representedObject as? String == raw { return item }
        if let sub = item.submenu, let found = find(sub) { return found }
      }
      return nil
    }
    return NSApp.mainMenu.flatMap(find)
  }
}
