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

      // Back in the first window, a click on B's tile in its workspace row (pressed in: another window shows it) brings
      // the second window forward.
      try await ctx.env.ensureForeground(w)
      try await ctx.waitUntil("the first window is active", timeout: 3) { windows.active === first }
      let frame = try await ctx.workspaceRowTile(d, w, b.ws, app: first)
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

    // Every window draws Agent hub after the person's workspaces and keeps its "+"; a window closed with its New Page
    // unused leaves its workspace, without that page.
    s.test("windows: a second window on another workspace; both draw Agent hub and keep their \"+\"; closed, its workspace stays without its unused New Page", timeout: 60,
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      let a = try await ctx.workspace(d, "Plus A", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      await d.e2eSelectWorkspace(id: a.ws)
      _ = try await ctx.readyBrowser(d, w, a["a"])
      try await ctx.waitUntil("the first window has its \"+\"", timeout: 3) { first.sidebar.dropFrames.newWorkspaceButton != nil }
      let agents = first.actions.ensureAgents()
      let other = first.actions.createWorkspace(title: "Plus B", icon: "🪟", goTo: false)
      ctx.onCleanup { if first.library.workspaces.contains(other) { first.actions.deleteWorkspace(other, undoable: false, userInitiated: false) } }
      let workspaceCount = first.library.workspaces.count
      ctx.capture(w, "windows-plus-first-before-new-window")

      let second = windows.openWindow(showing: other, frame: nil)
      second.newPage(inSide: false)
      let w2 = try ctx.unwrap(second.window, "second window")
      ctx.onCleanup { if !second.isClosed { w2.close() } }
      try await ctx.waitUntil("the second window is the active one, on its workspace", timeout: 4) {
        windows.active === second && second.currentWorkspace === other
      }
      ctx.expectEqual(first.library.workspaces.count, workspaceCount, "no workspace made for the window")

      // Both windows draw Agent hub, the last, and keep "+"; ⌘ numbers reach it from both (with nine or fewer).
      for (name, app) in [("first", first), ("second", second)] {
        ctx.expect(app.drawnWorkspaces.last === agents, "Agent hub is drawn last", name)
        if app.drawnWorkspaces.count <= 9 { ctx.expect(app.numberedWorkspaceIDs.contains(agents.id), "⌘ numbers reach Agent hub", name) }
      }
      try await ctx.waitUntil("each window keeps its \"+\"", timeout: 4) {
        first.sidebar.dropFrames.newWorkspaceButton != nil && second.sidebar.dropFrames.newWorkspaceButton != nil
      }
      if second.workspaceRow.isOn { ctx.expect(E2EViewFrames.frame("sidebar.create", in: w2) != nil, "the corner \"+\" with its menu stays") }
      await ctx.sleep(0.3)
      ctx.capture(w, "windows-plus-first-after-new-window")
      ctx.capture(w2, "windows-plus-new-window")

      // The second window closed with its New Page unused: the workspace stays, the page goes.
      w2.close()
      try await ctx.waitUntil("the second window closes", timeout: 4) { second.isClosed }
      ctx.expect(first.library.workspaces.contains(other), "the workspace stays when its window closes")
      ctx.expect(!other.tabs.contains(where: \.isFreshNewPage), "its unused New Page goes")
    }

    // ⇧⌘N (Classic: Chrome's New Incognito Window) showed the new window in Magic's light chrome on New Page's gradient
    // for about 0.3 s, then incognito's ink: the window's views were made before its palette turned incognito, and its
    // order-front drew and committed them before the key's turn handed them the incognito palette. Then, dark, it showed
    // an empty workspace (an opaque sidebar, a bare top bar) until its New Page came, made after the window was shown,
    // with the frame's glass. Only the screen shows all of it (the window server's picture of the window alone was
    // already dark), so the screen is filmed at its own rate from before the key, over a still, loaded page: the first
    // frame that differs from it is the new window's first, dark, and once the window's own open animation is over
    // every frame is the settled one. Every main window's views are watched too, at each becoming key (inside the
    // order-front: its New Page is shown) and after every turn's commit.
    s.test("windows: ⇧⌘N in Classic shows the incognito New Page from its first frame, never an ordinary New Page",
           timeout: 60, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      guard !E2EBackground.enabled, E2ECapture.screenCaptureAllowed else {
        try ctx.skip("films the screen: in front with --screen-capture (\(E2ECapture.screenCaptureSkipReason ?? "background mode"))")
      }
      let (d, w) = try await ctx.shell()
      let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      let env = try ctx.unwrap(first.commandSystem, "command system").env
      let mapping = env.shortcuts.mappingMode
      env.setMappingMode(.classic)
      ctx.onCleanup { env.setMappingMode(mapping) }
      let t = try await ctx.workspace(d, "Before private", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      await d.e2eSelectWorkspace(id: t.ws)
      _ = try await ctx.readyBrowser(d, w, t["a"])
      let workspaces = Set(first.library.workspaces.map(\.id))
      ctx.onLateCleanup {
        for made in first.library.workspaces where made.isPrivate && !workspaces.contains(made.id) {
          await d.e2eDeleteWorkspace(id: made.id.uuidString)
        }
      }
      try await ctx.env.ensureForeground(w)
      // A screen recording of this window and the part of the screen a new one opens over (cascaded from it).
      let filmed = ctx.artifactDirectory.appendingPathComponent("private-window-film")
      let film = try ctx.unwrap(E2EWindowFilm(window: w, directory: filmed, fps: 60, seconds: 8,
                                              region: w.frame.union(w.frame.offsetBy(dx: 28, dy: -28))), "a film of the screen")
      ctx.onCleanup { _ = try? await film.finish() }
      await ctx.sleep(1)   // the recording's own start is over before the key
      let watch = PrivateWindowFirstFrames(windows: windows, first: w)
      watch.start()
      ctx.onCleanup {
        watch.stop()
        env.modals.dismiss()
        for other in windows.open where other !== first && !other.isClosed { other.window?.close() }
      }

      let keyAt = ProcessInfo.processInfo.systemUptime
      film.mark("key ⇧⌘N")
      await E2EInput.press("n", modifiers: [.command, .shift], in: w)
      watch.sample("pressed")
      try await ctx.waitUntil("an incognito New Page shows", timeout: 5) { watch.samples.last?.contains("incognitoNewPage=true") == true }
      await ctx.sleep(1)
      watch.stop()
      ctx.log("FILM private-window: \(try await film.finish()) frames")
      ctx.log("windows after ⇧⌘N: \(windows.open.count); private workspace in the first window: \(first.currentWorkspace?.isPrivate == true)")
      ctx.log("samples:\n" + watch.samples.prefix(60).joined(separator: "\n"))
      for (name, image) in watch.shots { if let png = E2ECapture.pngData(image) { _ = ctx.attach(png, name: name + ".png") } }
      let shown = watch.samples.filter { $0.contains("visible=true") }
      // As it's ordered in (its becoming key, inside its order-front): its New Page is already the window's page (the
      // page card takes it in the root's layout, as the window first draws).
      let keyed = watch.samples.first { $0.hasPrefix("key new") } ?? "no key sample"
      ctx.expect(keyed.contains("newPageShown=true"), "the new window shows its New Page as it's ordered in", keyed)
      ctx.expect(!shown.contains { $0.contains("ordinaryNewPage=true") }, "no ordinary New Page in any window after ⇧⌘N",
                 shown.first { $0.contains("ordinaryNewPage=true") } ?? "")
      // The film: the still page, then the new window's first frame on screen, dark (incognito's ink and chrome), never
      // Magic's light New Page. A screen recording only (window captures miss it).
      let marks = (try? String(contentsOf: filmed.appendingPathComponent("marks.txt"), encoding: .utf8)) ?? ""
      guard marks.contains("screen recording (") else { try ctx.skip("the screen recording didn't start: \(marks)") }
      let frames = PrivateWindowFirstFrames.film(filmed)
      ctx.log(PrivateWindowFirstFrames.timing(frames, keyAt: keyAt, firstFrameUptime: film.firstFrameUptime))
      let lumas = frames.map(\.luma)
      ctx.log("film brightness: " + lumas.map { String(format: "%.0f", $0) }.joined(separator: " "))
      let still = try ctx.unwrap(lumas.first, "the film's first frame")
      let settled = try ctx.unwrap(frames.last, "the film's last frame")
      let firstNew = lumas.firstIndex { abs($0 - still) > 15 }
      ctx.expect(firstNew != nil, "the new window shows on film")
      if let firstNew {
        ctx.expect(lumas[firstNew] < 90, "the new window's first frame on screen is dark (incognito)",
                   String(format: "frame %d: brightness %.0f, the page before it %.0f", firstNew, lumas[firstNew], still))
        // Past the window's own open animation (AppKit's, a few frames), nothing more comes: no New Page, sidebar color
        // or top bar arriving later. Mean per-pixel difference from the settled frame, 0-255 (settled frames: ~0.1).
        let from = frames[firstNew].time + PrivateWindowFirstFrames.openAnimation
        let diffs = frames.indices.filter { frames[$0].time >= from }
          .map { ($0, PrivateWindowFirstFrames.difference(frames[$0].gray, settled.gray)) }
        ctx.log("film difference from the settled frame from frame \(diffs.first?.0 ?? -1): "
                + diffs.map { String(format: "%.1f", $0.1) }.joined(separator: " "))
        let off = diffs.first { $0.1 > 1.5 }
        ctx.expect(!diffs.isEmpty && off == nil, "the new window is settled once it's open: nothing arrives later",
                   off.map { String(format: "frame %d (%.0f ms after the window's first): %.1f from the settled frame",
                                    $0.0, (frames[$0.0].time - frames[firstNew].time) * 1000, $0.1) } ?? "")
      }
      ctx.expect(!shown.contains { $0.contains("private=true") && $0.contains("paletteIncognito=false") },
                 "a window showing the private workspace draws incognito", shown.first { $0.contains("private=true") && $0.contains("paletteIncognito=false") } ?? "")
    }

    // An ordinary new window (⌘N in Classic) on film, for a before/after of how windows come on screen: a capture
    // only, when a film is asked for (`DEW_E2E_RECORD_VIDEO=1`, in front with `--screen-capture`). The film's brightness
    // and each frame's difference from the settled one go to the log.
    s.test("windows: ⌘N in Classic opens an ordinary window, on film", timeout: 60, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      guard E2EVideoRecorder.isRequested, !E2EBackground.enabled, E2ECapture.screenCaptureAllowed else {
        try ctx.skip("a film only: DEW_E2E_RECORD_VIDEO=1, in front with --screen-capture")
      }
      let (d, w) = try await ctx.shell()
      let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      let env = try ctx.unwrap(first.commandSystem, "command system").env
      let mapping = env.shortcuts.mappingMode
      env.setMappingMode(.classic)
      ctx.onCleanup { env.setMappingMode(mapping) }
      let t = try await ctx.workspace(d, "Before ordinary", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      await d.e2eSelectWorkspace(id: t.ws)
      _ = try await ctx.readyBrowser(d, w, t["a"])
      try await ctx.env.ensureForeground(w)
      let filmed = ctx.artifactDirectory.appendingPathComponent("ordinary-window-film")
      let film = try ctx.unwrap(E2EWindowFilm(window: w, directory: filmed, fps: 60, seconds: 8,
                                              region: w.frame.union(w.frame.offsetBy(dx: 28, dy: -28))), "a film of the screen")
      ctx.onCleanup {
        _ = try? await film.finish()
        for other in windows.open where other !== first && !other.isClosed { other.window?.close() }
      }
      await ctx.sleep(1)   // the recording's own start is over before the key
      let keyAt = ProcessInfo.processInfo.systemUptime
      film.mark("key ⌘N")
      await E2EInput.press("n", modifiers: .command, in: w)
      try await ctx.waitUntil("a second window opens", timeout: 5) { windows.open.count == 2 }
      await ctx.sleep(1.5)
      ctx.log("FILM ordinary-window: \(try await film.finish()) frames; its workspace: "
              + (windows.open.first { $0 !== first }?.currentWorkspace.map(\.displayTitle) ?? "-"))
      let frames = PrivateWindowFirstFrames.film(filmed)
      ctx.log(PrivateWindowFirstFrames.timing(frames, keyAt: keyAt, firstFrameUptime: film.firstFrameUptime))
      ctx.log("film brightness: " + frames.map { String(format: "%.0f", $0.luma) }.joined(separator: " "))
      if let settled = frames.last {
        ctx.log("film difference from the settled frame: "
                + frames.map { String(format: "%.1f", PrivateWindowFirstFrames.difference($0.gray, settled.gray)) }.joined(separator: " "))
      }
      ctx.expect(!frames.isEmpty, "filmed")
    }

    // A new window's once-per-process costs (`WindowOpenPrewarm`) are paid ahead, never at launch's expense: armed after
    // the launch's first commit, it starts once the saved windows are back and the main thread is quiet, and runs its
    // steps one at a time with a gap between them, then stops; an account switch or quit stops it where it is.
    s.test("windows: the window-open prewarm waits for the launch to settle, then runs in small steps", timeout: 60,
           requires: [.shellDriver]) { ctx in
      guard WindowOpenPrewarm.isOn else { try ctx.skip("off: DEW_WINDOW_PREWARM=0") }
      _ = try await ctx.shell()
      let prewarm = WindowOpenPrewarm.shared
      try await ctx.waitUntil("the prewarm finishes", timeout: 30) { prewarm.finished }
      ctx.expect(LaunchAfterShow.launch != nil, "the launch's after-show steps ran first")
      let settled = try ctx.unwrap(prewarm.settledAt, "the launch settled")
      ctx.expect(settled >= (prewarm.armedAt ?? .infinity), "settled after it was armed")
      let report = prewarm.report
      ctx.log("prewarm steps: " + report.map { String(format: "%@ %.1f ms", $0.name, $0.ms) }.joined(separator: ", "))
      ctx.expectEqual(report.map(\.name), ["lazySearchModel", "lazySearchViewsMade", "lazySearchViewsLaidOut", "lazySearchViewsFitted",
                                              "lazySearchViewsDrawn"],
                      "every step ran, in order")
      ctx.expect(report.allSatisfy { $0.at >= settled }, "no step before the launch settled")
      let gaps = zip(report, report.dropFirst()).map { $1.at - $0.at }
      ctx.expect(gaps.allSatisfy { $0 >= WindowOpenPrewarm.gap - 0.005 }, "a gap between steps", "\(gaps)")

      // Stopped as an account switch or quit stops it (`cancel`): no step after, nothing woken for it any more. At once,
      // and once its first steps have run.
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let atOnce = WindowOpenPrewarm()
      atOnce.arm(app.services)
      atOnce.cancel()
      await ctx.sleep(1.2)
      ctx.expect(atOnce.finished && atOnce.report.isEmpty && !atOnce.isWaking, "canceled at once: no step, nothing woken",
                 "\(atOnce.report.map(\.name)) waking \(atOnce.isWaking)")
      let midway = WindowOpenPrewarm()
      midway.arm(app.services)
      try await ctx.waitUntil("its first steps", timeout: 20) { midway.report.count >= 2 }
      midway.cancel()
      let ran = midway.report.count
      await ctx.sleep(1.2)
      ctx.expect(midway.finished && midway.report.count == ran && !midway.isWaking, "canceled midway: no step after, nothing woken",
                 "\(midway.report.map(\.name)) waking \(midway.isWaking)")
    }

    // ⇧⌘N's window is ordered in with its New Page's search at rest (the page's own card), so building the live bar doesn't
    // hold its first frame back; the live bar takes over after that frame's commit. Keys typed in between wait for its
    // field and reach it in order: ⇧⌘N and the keys go back to back, before the app's run loop can commit anything.
    s.test("windows: keys typed right after ⇧⌘N reach the new private window's search, in order; its first frame shows the search at rest",
           timeout: 60, requires: [.shellDriver, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      let env = try ctx.unwrap(first.commandSystem, "command system").env
      let mapping = env.shortcuts.mappingMode
      env.setMappingMode(.classic)
      ctx.onCleanup { env.setMappingMode(mapping) }
      let workspaces = Set(first.library.workspaces.map(\.id))
      ctx.onLateCleanup {
        for made in first.library.workspaces where made.isPrivate && !workspaces.contains(made.id) {
          await d.e2eDeleteWorkspace(id: made.id.uuidString)
        }
      }
      ctx.onCleanup {
        env.modals.dismiss()
        for other in windows.open where other !== first && !other.isClosed { other.window?.close() }
      }
      try await ctx.env.ensureForeground(w)
      // At the first commit with the new window on screen: its search at rest or live.
      let typed = "dew 42 ok"
      let firstFrame = NewWindowSearchFirstFrame(windows: windows, first: first)
      firstFrame.typed = typed
      firstFrame.start()
      ctx.onCleanup { firstFrame.stop() }
      E2EInput.pressNow(WindowInput.Key.character("n")!, modifiers: [.command, .shift], in: w)
      let priv = try ctx.unwrap(windows.open.first { $0 !== first && !$0.isClosed && $0.currentWorkspace?.isPrivate == true },
                                "the private window, at once")
      let privWindow = try ctx.unwrap(priv.window, "its window")
      for c in typed { if let key = WindowInput.Key.character(c) { E2EInput.pressNow(key, in: privWindow) } }
      try await ctx.waitUntil("the typed keys in its search field", timeout: 5) {
        CommandBarFieldRegistry.field?.window === privWindow && CommandBarFieldRegistry.field?.stringValue == typed
      }
      ctx.expectEqual(CommandBarFieldRegistry.field?.stringValue, typed, "every key, in order")
      firstFrame.stop()
      ctx.log("first frame: \(firstFrame.state ?? "not seen")")
      ctx.expectEqual(firstFrame.state, "at rest", "the new window's first frame shows its search at rest")
      // The live search is built right after that first frame, and the held keys come back to it as soon as it's in,
      // not at the next event that happens to wake the app. The field then takes them at its own pace (each one
      // updates the results).
      let live = try ctx.unwrap(firstFrame.msToLive, "when the search went live")
      let delivered = try ctx.unwrap(firstFrame.msLiveToKeyDelivered, "when the first held key came back")
      ctx.log(String(format: "search live %.1f ms after the first frame; then: first held key back %.1f ms, first key in its field %.1f ms, all of them %.1f ms",
                     live, delivered, firstFrame.msLiveToTextChange ?? -1, firstFrame.msLiveToTyped ?? -1))
      ctx.expect(delivered <= 50, "the held keys come back within a few frames of the search going live (\(Int(delivered)) ms)")
    }

    // The fresh side New Page a closing window leaves behind went, and closed the split screen of
    // the window that became active.
    s.test("windows: closing a window with a fresh side New Page keeps the other window's split screen", timeout: 60,
           requires: [.shellDriver, .fixtures]) { ctx in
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

    // With "Allow multiple empty pages" on: what's typed in an empty page's search stays with the page when its window
    // closes, for the window that shows its workspace next.
    s.test("windows: closing a window keeps what's typed in its empty page for the window that shows it next", timeout: 60,
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      let system = try ctx.unwrap(first.commandSystem, "command system")
      let multiple = first.preferences.multipleEmptyPages
      ctx.onCleanup { system.env.modals.dismiss(); first.preferences.multipleEmptyPages = multiple }
      let a = try await ctx.workspace(d, "Typed A", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let b = try await ctx.workspace(d, "Typed B", tree: [("b", [])], urls: [try ctx.fixture("/nav/b.html")])
      let workspaceB = try ctx.unwrap(first.library.workspaces.first { $0.id.uuidString == b.ws }, "workspace B")
      await d.e2eSelectWorkspace(id: a.ws)
      _ = try await ctx.readyBrowser(d, w, a["a"])
      first.preferences.multipleEmptyPages = true

      first.openNewWindow()
      try await ctx.waitUntil("a second window opens", timeout: 4) { windows.open.count == 2 && windows.active !== first }
      let second = try ctx.unwrap(windows.active, "second window's state")
      let w2 = try ctx.unwrap(second.window, "second window")
      ctx.onCleanup { if !second.isClosed { w2.close() } }
      try await ctx.env.ensureForeground(w2)
      await d.e2eSelectWorkspace(id: b.ws)
      try await ctx.waitUntil("the second window shows B", timeout: 10) { ctx.isDisplayed(d, w2, b["b"]) }
      system.env.modals.dismiss()
      system.env.run(.newPage, keyboardShortcut: true)
      try await ctx.waitUntil("a New Page there, its search open", timeout: 4) {
        workspaceB.primaryTab?.isFreshNewPage == true && system.env.isEmbeddedNewPageSearch(system.env.modals.modal)
      }
      let page = try ctx.unwrap(workspaceB.primaryTab, "the New Page")
      await ctx.sleep(0.3)
      await E2EInput.type("half a thought", in: w2)
      try await ctx.waitUntil("typed", timeout: 3) { system.currentLazySearchModel?.searchText == "half a thought" }

      windows.close(second)
      try await ctx.waitUntil("the second window closes", timeout: 4) { windows.open.count == 1 && second.isClosed && windows.active === first }
      ctx.expect(workspaceB.tabs.contains(page), "the empty page stays")
      try await ctx.env.ensureForeground(w)
      await d.e2eSelectWorkspace(id: b.ws)
      try await ctx.waitUntil("the first window shows it", timeout: 4) { first.displayedPrimaryTab === page }
      try await ctx.waitUntil("with what was typed", timeout: 4) { page.liveState.searchModel?.searchText == "half a thought" }
    }

    // "Current workspace only" counted the windows' workspaces only when a page loaded or a window
    // switched workspace, not when a window opened or closed.
    s.test("windows: notifications from the current workspace only: a page another window shows isn't muted, and is again once it closes",
           timeout: 60, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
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
           requires: [.shellDriver, .fixtures]) { ctx in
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
           timeout: 60, requires: [.shellDriver, .fixtures]) { ctx in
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

/// Every main window's first frames after a key ("windows: ⇧⌘N in Classic shows the incognito New Page …"): from `start`,
/// at each window becoming key (inside its order-front, which draws it) and after every turn's commit, whether it shows an
/// ordinary New Page, the incognito one, a private workspace and an incognito palette; and the window server's picture of a
/// new window at its first samples; and a picture's brightness.
@MainActor
final class PrivateWindowFirstFrames {
  private let windows: BrowserWindows
  private let first: NSWindow
  private var before: Set<ObjectIdentifier> = []
  private var observer: CFRunLoopObserver?
  private var keyed: NSObjectProtocol?
  private(set) var samples: [String] = []
  private(set) var shots: [(String, CGImage)] = []

  init(windows: BrowserWindows, first: NSWindow) {
    self.windows = windows
    self.first = first
  }

  func start() {
    before = Set(NSApp.windows.map(ObjectIdentifier.init))
    // After AppKit's display cycle and CA's commit (beforeWaiting at ~1,999,000 / 2,000,000).
    let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 3_000_000) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.sample("turn") }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    self.observer = observer
    keyed = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil) { [weak self] _ in
      MainActor.assumeIsolated { self?.sample("key") }
    }
  }

  func stop() {
    if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
    observer = nil
    if let keyed { NotificationCenter.default.removeObserver(keyed) }
    keyed = nil
  }

  func sample(_ when: String) {
    for window in NSApp.windows where window is MainWindow && (window === first || !before.contains(ObjectIdentifier(window))) {
      var ordinary = false
      var incognito = false
      func walk(_ view: NSView) {
        if !view.isHiddenOrHasHiddenAncestor {
          if view is NewPage { ordinary = true }
          if view is IncognitoNewPage { incognito = true }
        }
        view.subviews.forEach(walk)
      }
      if let content = window.contentView { walk(content) }
      let app = windows.open.first { $0.window === window }
      let palette = app?.palette.incognito
      let isNew = window !== first
      samples.append("\(when) \(isNew ? "new" : "first") visible=\(window.isVisible) ordinaryNewPage=\(ordinary)"
                     + " incognitoNewPage=\(incognito) newPageShown=\(app?.displayedPrimaryTab?.isNewPage == true)"
                     + " private=\(app?.currentWorkspace?.isPrivate == true)"
                     + " paletteIncognito=\(palette.map(String.init) ?? "-")")
      if window.isVisible, isNew || incognito || ordinary, shots.count < 8, let image = E2ECapture.windowImage(window) {
        shots.append((String(format: "windows-private-first-%02d-%@-%@", shots.count, when, isNew ? "new" : "first"), image))
      }
    }
  }

  /// How long AppKit's own open animation of a window lasts on film, at most: its frames aren't the settled window yet.
  static let openAnimation: TimeInterval = 0.25

  /// A film's frames (`E2EWindowFilm`'s `frames.ffconcat`, in order): when each shows (seconds from the first), its mean
  /// brightness, and a small gray copy for differences.
  static func film(_ directory: URL) -> [(time: TimeInterval, luma: Double, gray: [UInt8])] {
    guard let list = try? String(contentsOf: directory.appendingPathComponent("frames.ffconcat"), encoding: .utf8) else { return [] }
    var frames: [(time: TimeInterval, luma: Double, gray: [UInt8])] = []
    var time: TimeInterval = 0
    var pending: String?
    func add(_ name: String) {
      guard let source = CGImageSourceCreateWithURL(directory.appendingPathComponent(name) as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
      frames.append((time, luma(image), gray(image)))
    }
    for line in list.split(separator: "\n") {
      if line.hasPrefix("file ") {
        if let name = pending { add(name) }
        pending = line.dropFirst(5).trimmingCharacters(in: CharacterSet(charactersIn: "' "))
      } else if line.hasPrefix("duration "), let name = pending {
        add(name)
        pending = nil
        time += Double(line.dropFirst(9).trimmingCharacters(in: .whitespaces)) ?? 0
      }
    }
    if let name = pending { add(name) }
    return frames
  }

  /// From the key to the new window's first frame on screen (the first that differs from the still page before it) and to
  /// the first that matches the settled one (the film's last), in ms: `TIMING key→first … ms, key→settled … ms`.
  static func timing(_ frames: [(time: TimeInterval, luma: Double, gray: [UInt8])], keyAt: TimeInterval,
                     firstFrameUptime: TimeInterval?) -> String {
    guard let origin = firstFrameUptime, let still = frames.first, let settled = frames.last,
          let first = frames.firstIndex(where: { abs($0.luma - still.luma) > 15 }) else { return "TIMING unavailable" }
    let match = frames.indices.first { $0 >= first && difference(frames[$0].gray, settled.gray) < 1.5 } ?? frames.count - 1
    let ms = { (i: Int) in (origin + frames[i].time - keyAt) * 1000 }
    return String(format: "TIMING key→first %.1f ms, key→settled %.1f ms (frames %d, %d)", ms(first), ms(match), first, match)
  }

  /// `image` at 160 × 100, gray (Rec. 601).
  static func gray(_ image: CGImage) -> [UInt8] {
    let width = 160, height = 100
    var pixels = [UInt8](repeating: 0, count: width * height)
    guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
    else { return pixels }
    context.interpolationQuality = .medium
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return pixels
  }

  /// The mean per-pixel difference (0-255) of two `gray` copies.
  static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
    guard a.count == b.count, !a.isEmpty else { return 255 }
    var total = 0
    for i in a.indices { total += abs(Int(a[i]) - Int(b[i])) }
    return Double(total) / Double(a.count)
  }

  /// The mean brightness (0-255, Rec. 601) of `image` over black.
  static func luma(_ image: CGImage) -> Double {
    let side = 32
    var pixels = [UInt8](repeating: 0, count: side * side * 4)
    guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return 0 }
    context.setFillColor(.black)
    context.fill(CGRect(x: 0, y: 0, width: side, height: side))
    context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
    var total = 0.0
    for i in stride(from: 0, to: pixels.count, by: 4) {
      total += 0.299 * Double(pixels[i]) + 0.587 * Double(pixels[i + 1]) + 0.114 * Double(pixels[i + 2])
    }
    return total / Double(side * side)
  }
}

/// The new window's New Page search at its first commit on screen (beforeWaiting or a run loop's exit, after Core
/// Animation's 2,000,000 and before the live bar's attach at 2,000,002): "at rest" (the page's own card, no live bar
/// yet) or "live". With `typed` set, also when the live search is in (right after the attach, at 2,000,003), and when
/// its field takes the first held key and holds all of `typed` (its text-change notices).
@MainActor
final class NewWindowSearchFirstFrame {
  private let windows: BrowserWindows
  private weak var first: AppState?
  private var observers: [CFRunLoopObserver] = []
  private weak var shown: AppState?
  private(set) var state: String?
  var typed: String?
  private var firstFrameAt: CFTimeInterval?
  private var liveAt: CFTimeInterval?
  private var typedAt: CFTimeInterval?
  private var keyDeliveredAt: CFTimeInterval?
  private var keyMonitor: Any?
  private var textChangedAt: CFTimeInterval?
  private var textChanges: NSObjectProtocol?
  /// From the search going live to the first key event reaching the app after it (the held keys, sent again).
  var msLiveToKeyDelivered: Double? { Self.ms(liveAt, keyDeliveredAt) }
  /// From the search going live to its field's first text change (the first held key typed into it).
  var msLiveToTextChange: Double? { Self.ms(liveAt, textChangedAt) }
  /// From the first frame to the end of the pass that made the search live (its build and layout).
  var msToLive: Double? { Self.ms(firstFrameAt, liveAt) }
  /// From the search going live to its field holding all of `typed`.
  var msLiveToTyped: Double? { Self.ms(liveAt, typedAt) }
  private static func ms(_ from: CFTimeInterval?, _ to: CFTimeInterval?) -> Double? {
    guard let from, let to else { return nil }
    return (to - from) * 1000
  }

  init(windows: BrowserWindows, first: AppState) {
    self.windows = windows
    self.first = first
  }

  func start() {
    let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
    let sampler = CFRunLoopObserverCreateWithHandler(nil, activities, true, 2_000_001) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.sample() }
    }
    let afterAttach = CFRunLoopObserverCreateWithHandler(nil, activities, true, 2_000_003) { [weak self] _, _ in
      MainActor.assumeIsolated {
        guard let self, self.liveAt == nil, let shown = self.shown, !shown.newPageSearchWaitsForFirstCommit else { return }
        self.liveAt = CACurrentMediaTime()
      }
    }
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      nonisolated(unsafe) let event = event
      MainActor.assumeIsolated {
        guard let self, self.liveAt != nil, self.keyDeliveredAt == nil, event.window === self.shown?.window else { return }
        self.keyDeliveredAt = CACurrentMediaTime()
      }
      return event
    }
    textChanges = NotificationCenter.default.addObserver(forName: NSControl.textDidChangeNotification, object: nil, queue: nil) {
      [weak self] note in
      let changed = (note.object as AnyObject?).map(ObjectIdentifier.init)
      MainActor.assumeIsolated {
        guard let self, let field = CommandBarFieldRegistry.field, changed == ObjectIdentifier(field),
              field.window === self.shown?.window else { return }
        let now = CACurrentMediaTime()
        if self.textChangedAt == nil { self.textChangedAt = now }
        if self.typedAt == nil, let typed = self.typed, field.stringValue == typed { self.typedAt = now }
      }
    }
    for observer in [sampler, afterAttach] {
      if let observer { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes); observers.append(observer) }
    }
  }

  func stop() {
    for observer in observers { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
    observers = []
    if let textChanges { NotificationCenter.default.removeObserver(textChanges) }
    textChanges = nil
    if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    keyMonitor = nil
  }

  private func sample() {
    if state != nil { return }
    guard let app = windows.open.first(where: { $0 !== first && !$0.isClosed }), let window = app.window,
          window.isVisible, let content = window.contentView else { return }
    var host: NewPageSearchHost?
    func walk(_ view: NSView) {
      if let found = view as? NewPageSearchHost, !found.isHiddenOrHasHiddenAncestor { host = found }
      view.subviews.forEach(walk)
    }
    walk(content)
    guard let host else { return }
    state = host.search == nil ? "at rest" : "live"
    firstFrameAt = CACurrentMediaTime()
    shown = app
  }
}
