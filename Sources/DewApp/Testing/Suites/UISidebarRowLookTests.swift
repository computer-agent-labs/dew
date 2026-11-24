import AppKit
import DewCore
import DewEngine

/// A page row's pill is a button that triggers on a tap (`TabRowView.pillButton`), not a `ButtonStyle` button with
/// SwiftUI's press tracking, which the row never showed (it draws its own press) and which was about a quarter of each
/// row's layout in a workspace switch's frame. Same look, same clicks: the rows are drawn with each button in turn
/// (`TabRowView.pillPressTracking`, what `DEW_ROW_LAYOUT_OLD=1` sets) and compared, plain, selected, hovered and
/// loading; and a click, a ⌘-click and a double-click do what they did.
extension UISuites {
  func addSidebarRowLookTests(_ s: E2ESuite) {
    // A double-click's rename flickered shut in every workspace the workspace row keeps a
    // preview of. The current workspace's own preview, parked hidden behind the real column, drew the page's row too,
    // and its rename field took the keys from the list's as it opened, ending the rename.
    // In front: the rename's field must hold the window's keys, which an inactive app's window never has.
    s.test("sidebar: a double-click's rename stays open, with the keys, while the workspace row keeps a preview of the workspace",
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let t = try await ctx.workspace(d, "Rename beside its preview", tree: [("a", []), ("b", [])])
      _ = try await ctx.workspace(d, "Rename neighbour", tree: [("x", [])])
      await d.e2eSelectWorkspace(id: t.ws)
      try await ctx.env.ensureForeground(w)
      await d.e2eSelectTab(id: t["a"])
      let row = try ctx.unwrap(app.workspaceRow, "row controller")
      try await ctx.waitUntil("the workspace's own preview is built behind the column", timeout: 10) {
        row.swipe.view?.currentPreviewBuilt == true
      }
      ctx.onCleanup { app.sidebar.renamingTabID = nil }
      // An earlier test's pages still closing end the rename: their workspace went at that test's end, and 30 loaded pages
      // take the engine seconds to close. As their engine windows go, Chromium hands the keys back to the page the double-
      // click's first click showed, which the focus pass gave them to before the second click (23 Nov: in long runs
      // the 30 pages of "30 pages loading at once" closed 0.05-0.4 s into the rename). They finish closing first: no engine
      // page open beyond those the app has, and the engine's windows settled past their 1 s straggler close.
      let closing = RenameCloses.pagesClosing(ctx, app)
      var last: (windows: Set<ObjectIdentifier>, closing: Int)?, since = Date()
      let settled = await ctx.poll(timeout: 30, interval: 0.05) {
        let now = (windows: RenameCloses.engineWindows(), closing: RenameCloses.pagesClosing(ctx, app))
        if last.map({ $0.windows != now.windows || $0.closing != now.closing }) ?? true { last = now; since = Date() }
        return now.closing <= 0 && Date().timeIntervalSince(since) >= 1.2
      }
      try ctx.require(settled, "earlier tests' pages have finished closing in the engine", RenameCloses.describe(ctx, app))
      ctx.log("pages of earlier tests still closing in the engine when the wait began: \(max(0, closing))")
      let f = try ctx.unwrap(await ctx.rowFrame(d, t["b"]), "row b")
      try ctx.require(app.currentWorkspace?.id.uuidString == t.ws, "the test's workspace is current at the double-click",
                      app.currentWorkspace?.title ?? "none")
      // What happened, when the rename fails: every change to the rename, the window's keys and the key window, and
      // what each click hit, timed from the first mouse-down. Said, with a capture, only on a failure, before the cleanup.
      let trace = RenameTrace(app, w, names: ["a": t["a"], "b": t["b"]])
      ctx.onCleanup { trace.stop() }
      do {
        await E2EInput.click(at: NSPoint(x: f.minX + min(70, f.width / 3), y: f.midY), in: w, clickCount: 2)
        try await ctx.waitUntil("the double-click renames b", timeout: 3) { app.sidebar.renamingTabID?.uuidString == t["b"] }
        await ctx.sleep(0.8)
        let editor = w.firstResponder as? NSTextView
        let field = editor?.delegate as? SidebarNSTextField
        ctx.expect(app.sidebar.renamingTabID?.uuidString == t["b"], "b is still being renamed 0.8 s later",
                   app.sidebar.renamingTabID?.uuidString ?? "nil")
        ctx.expect(field != nil && field?.isHiddenOrHasHiddenAncestor == false, "the list's rename field has the keys",
                   String(describing: w.firstResponder.map { type(of: $0) }))
      } catch {
        trace.report(ctx, w, RenameCloses.describe(ctx, app))
        throw error
      }
      if ctx.assertions.contains(where: { !$0.passed }) { trace.report(ctx, w, RenameCloses.describe(ctx, app)) }
      trace.stop()
    }

    s.test("sidebar: a page row looks the same with its tap button as with the old button: plain, selected, hovered and loading",
           requires: [.shellDriver, .fixtures, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.lockedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let shipped = TabRowView.pillPressTracking
      ctx.onCleanup {
        TabRowView.pillPressTracking = shipped
        TabRowView.pillStylesDrawn = nil
        FullKeyboardAccess.shared.override = nil
      }
      // Full Keyboard Access off, where the two buttons differ (on, both are the old one).
      FullKeyboardAccess.shared.override = false
      let t = try await ctx.workspace(d, "Row look", tree: [("a", []), ("b", []), ("c", [])])
      let other = try await ctx.workspace(d, "Row look other", tree: [("x", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let pageA = try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == t["a"] }, "page a")
      try await ctx.env.ensureForeground(w)
      let content = try ctx.unwrap(w.contentView, "content view")
      let away = NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY)
      @MainActor func hoveredID() -> String? { app.currentWorkspace?.liveState.hoveringTab?.id.uuidString }

      /// The row's pixels (its pill, the emboss's shadow beside it) in a capture of the window, as RGBA.
      @MainActor func row(_ id: String, _ name: String) async throws -> (pixels: [UInt8], width: Int, height: Int) {
        let f = try ctx.unwrap(await ctx.rowFrame(d, id), "row \(name)")
        let image = try ctx.unwrap(ctx.capture(w, name), "a capture of the window")
        let scale = CGFloat(image.width) / w.frame.width
        let bleed = TabListContainerView.bleed - 1
        let area = CGRect(x: (f.minX - bleed) * scale, y: (w.frame.height - f.maxY) * scale,
                          width: (f.width + 2 * bleed) * scale, height: f.height * scale).integral
        let crop = try ctx.unwrap(image.cropping(to: area), "row \(name) in the capture")
        let space = try ctx.unwrap(CGColorSpace(name: CGColorSpace.sRGB), "sRGB")
        var buf = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        let cg = try ctx.unwrap(CGContext(data: &buf, width: crop.width, height: crop.height, bitsPerComponent: 8, bytesPerRow: crop.width * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), "bitmap")
        cg.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        return (buf, crop.width, crop.height)
      }

      /// The four states, drawn with the old button (`old`) or the tap one.
      @MainActor func draw(old: Bool) async throws -> [String: (pixels: [UInt8], width: Int, height: Int)] {
        let arm = old ? "old" : "new"
        TabRowView.pillPressTracking = old
        TabRowView.pillStylesDrawn = [:]
        // The rows take it when they're given a cell: away to another workspace and back.
        await d.e2eSelectWorkspace(id: other.ws)
        try await ctx.waitUntil("the other workspace in front (\(arm))", timeout: 5) { app.currentWorkspace?.id.uuidString == other.ws }
        await d.e2eSelectWorkspace(id: t.ws)
        try await ctx.waitUntil("the workspace in front (\(arm))", timeout: 5) { app.currentWorkspace === workspace }
        await d.e2eSelectTab(id: t["a"])
        _ = try await ctx.readyBrowser(d, w, t["a"])
        await E2EInput.hover(to: away, in: w)
        try await ctx.waitUntil("no row hovered (\(arm))", timeout: 2) { hoveredID() == nil }
        await ctx.sleep(0.6)
        // The rows really drew with this arm's button (a row that didn't draw again would compare one button with itself).
        let drawn = TabRowView.pillStylesDrawn ?? [:]
        ctx.expect(drawn[old, default: 0] >= 3 && drawn[!old] == nil, "the rows drew the \(arm) button only", "\(drawn)")
        var out: [String: (pixels: [UInt8], width: Int, height: Int)] = [:]
        out["plain"] = try await row(t["b"], "row-plain-\(arm)")
        out["selected"] = try await row(t["a"], "row-selected-\(arm)")

        let c = try ctx.unwrap(await ctx.rowFrame(d, t["c"]), "row c")
        await E2EInput.hover(to: NSPoint(x: c.midX, y: c.midY), in: w)
        try await ctx.waitUntil("row c hovered (\(arm))", timeout: 2) { hoveredID() == t["c"] }
        await ctx.sleep(0.7)   // its tint, then ⋯, lock and ✓ after 0.3 s
        out["hovered"] = try await row(t["c"], "row-hovered-\(arm)")
        await E2EInput.hover(to: away, in: w)
        try await ctx.waitUntil("row c no longer hovered (\(arm))", timeout: 2) { hoveredID() == nil }

        // Loading: the selected row's pill is its progress (40 %).
        let (state, content, pending) = (pageA.liveState.loadState, pageA.liveState.mainContentLoadedAt, pageA.liveState.navigationPendingSince)
        pageA.liveState.loadState = .loading(0.4)
        pageA.liveState.mainContentLoadedAt = nil
        pageA.liveState.navigationPendingSince = nil
        await ctx.sleep(0.7)   // the fill's spring
        out["loading"] = try await row(t["a"], "row-loading-\(arm)")
        pageA.liveState.loadState = state
        pageA.liveState.mainContentLoadedAt = content
        pageA.liveState.navigationPendingSince = pending
        await ctx.sleep(0.5)
        return out
      }

      let old = try await draw(old: true)
      let new = try await draw(old: false)
      for state in ["plain", "selected", "hovered", "loading"] {
        let a = try ctx.unwrap(old[state], "old \(state)"), b = try ctx.unwrap(new[state], "new \(state)")
        guard ctx.expect(a.width == b.width && a.height == b.height, "the \(state) row is the same size with both buttons",
                         "\(a.width)×\(a.height) vs \(b.width)×\(b.height)") else { continue }
        var differ = 0
        for i in stride(from: 0, to: a.pixels.count, by: 4) {
          let delta = max(abs(Int(a.pixels[i]) - Int(b.pixels[i])), abs(Int(a.pixels[i + 1]) - Int(b.pixels[i + 1])),
                          abs(Int(a.pixels[i + 2]) - Int(b.pixels[i + 2])))
          if delta > 8 { differ += 1 }
        }
        let share = Double(differ) / Double(max(1, a.width * a.height))
        ctx.log(String(format: "row look %@: %d of %d pixels differ (%.3f %%)", state, differ, a.width * a.height, share * 100))
        ctx.metric("rowLook.\(state).differPercent", share * 100)
        ctx.expect(share < 0.01, "the \(state) row looks the same with the tap button (under 1 % of its pixels differ)",
                   String(format: "%.2f %%", share * 100))
      }
    }

    s.test("sidebar: a page row's button, old and new: a click shows the page at once, also a click that moves a little or comes into an inactive window; a drag doesn't; ⌘-click and ⇧-click pick; a double-click renames",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.lockedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let shipped = TabRowView.pillPressTracking
      ctx.onCleanup {
        TabRowView.pillPressTracking = shipped
        TabRowView.pillStylesDrawn = nil
        FullKeyboardAccess.shared.override = nil
      }
      // The clicks with Full Keyboard Access off (where the arms differ); with it on, below.
      FullKeyboardAccess.shared.override = false
      let t = try await ctx.workspace(d, "Row clicks", tree: [("a", []), ("b", []), ("c", [])])
      let other = try await ctx.workspace(d, "Row clicks other", tree: [("x", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      try await ctx.env.ensureForeground(w)
      @MainActor func shown() -> String? { workspace.primaryTab?.id.uuidString }
      @MainActor func point(_ id: String) async throws -> NSPoint {
        let f = try ctx.unwrap(await ctx.rowFrame(d, id), "row \(ctx.name(d, id))")
        return NSPoint(x: f.minX + min(70, f.width / 3), y: f.midY)
      }
      @MainActor func clearSelection() async {
        workspace.liveState.selection = []
        await ctx.sleep(0.6)   // past a double-click's time
      }
      /// Mouse down at `from`, moved to `to` in `steps`, mouse up there.
      @MainActor func press(from: NSPoint, to: NSPoint, steps: Int) async {
        if let e = E2EInput.mouseEvent(.leftMouseDown, at: from, in: w) { E2EInput.dispatch(e) }
        await E2EInput.settle(0.03)
        for i in 1...steps {
          let k = CGFloat(i) / CGFloat(steps)
          let p = NSPoint(x: from.x + (to.x - from.x) * k, y: from.y + (to.y - from.y) * k)
          if let e = E2EInput.mouseEvent(.leftMouseDragged, at: p, in: w) { E2EInput.dispatch(e) }
          await E2EInput.settle(0.02)
        }
        if let e = E2EInput.mouseEvent(.leftMouseUp, at: to, in: w, pressure: 0) { E2EInput.dispatch(e) }
      }

      for old in [true, false] {
        let arm = old ? "old" : "new"
        TabRowView.pillPressTracking = old
        TabRowView.pillStylesDrawn = [:]
        await d.e2eSelectWorkspace(id: other.ws)
        try await ctx.waitUntil("the other workspace in front (\(arm))", timeout: 5) { app.currentWorkspace?.id.uuidString == other.ws }
        await d.e2eSelectWorkspace(id: t.ws)
        try await ctx.waitUntil("the workspace in front (\(arm))", timeout: 5) { app.currentWorkspace === workspace }
        await d.e2eSelectTab(id: t["a"])
        try await ctx.waitUntil("a shown (\(arm))", timeout: 3) { shown() == t["a"] }
        let drawn = TabRowView.pillStylesDrawn ?? [:]
        ctx.expect(drawn[old, default: 0] >= 3 && drawn[!old] == nil, "the rows drew the \(arm) button only", "\(drawn)")
        await ctx.sleep(0.6)

        // A click: at once, not after a double-click's time.
        let pb = try await point(t["b"])
        let clicked = CACurrentMediaTime()
        await E2EInput.click(at: pb, in: w)
        try await ctx.waitUntil("b shown (\(arm))", timeout: 3) { shown() == t["b"] }
        let took = CACurrentMediaTime() - clicked
        ctx.expect(took < NSEvent.doubleClickInterval * 0.7, "a click on b's row shows b without a double-click's wait (\(arm))",
                   String(format: "%.0f ms (double-click time %.0f ms)", took * 1000, NSEvent.doubleClickInterval * 1000))
        await ctx.sleep(0.6)

        // A click that moves 5 pt between its down and up is still a click.
        let pc = try await point(t["c"])
        await press(from: pc, to: NSPoint(x: pc.x + 4, y: pc.y + 3), steps: 3)
        try await ctx.waitUntil("a click on c's row that moved 5 pt shows c (\(arm))", timeout: 2) { shown() == t["c"] }
        await ctx.sleep(0.6)

        // A drag past 10 pt is the page's drag, not a click; nor one that goes out past it and comes back.
        let pa = try await point(t["a"])
        await press(from: pa, to: NSPoint(x: pa.x + 13, y: pa.y), steps: 6)
        await ctx.sleep(0.5)
        if app.dragController.isDragging { app.dragController.finish() }
        ctx.expect(shown() == t["c"], "a 13 pt drag of a's row doesn't show a (\(arm))", shown() ?? "nil")
        await ctx.sleep(0.6)
        let pa1 = try await point(t["a"])
        if let e = E2EInput.mouseEvent(.leftMouseDown, at: pa1, in: w) { E2EInput.dispatch(e) }
        await E2EInput.settle(0.03)
        for x in [4.0, 8, 12, 15, 10, 6, 0, 2] {
          if let e = E2EInput.mouseEvent(.leftMouseDragged, at: NSPoint(x: pa1.x + x, y: pa1.y), in: w) { E2EInput.dispatch(e) }
          await E2EInput.settle(0.02)
        }
        if let e = E2EInput.mouseEvent(.leftMouseUp, at: NSPoint(x: pa1.x + 2, y: pa1.y), in: w, pressure: 0) { E2EInput.dispatch(e) }
        await ctx.sleep(0.5)
        if app.dragController.isDragging { app.dragController.finish() }
        ctx.expect(shown() == t["c"], "a drag of a's row out 15 pt, back to its start and on to 2 pt doesn't show a (\(arm))", shown() ?? "nil")
        await ctx.sleep(0.6)
        // The next click on a's row, where both drags started, is a click.
        let pa3 = try await point(t["a"])
        await E2EInput.click(at: pa3, in: w)
        try await ctx.waitUntil("a click on a's row after the drags shows a (\(arm))", timeout: 2) { shown() == t["a"] }
        await d.e2eSelectTab(id: t["c"])
        try await ctx.waitUntil("c shown again (\(arm))", timeout: 3) { shown() == t["c"] }
        await ctx.sleep(0.6)

        // ⌘-click picks without showing; ⇧-click picks a range (the rows top to bottom: locking b in the old arm's turn may
        // have moved it).
        var rows: [(id: String, y: CGFloat)] = []
        for id in [t["a"], t["b"], t["c"]] { rows.append((id, try ctx.unwrap(await ctx.rowFrame(d, id), "row").midY)) }
        let top = rows.max { $0.y < $1.y }!.id, bottom = rows.min { $0.y < $1.y }!.id
        let pTop = try await point(top)
        await E2EInput.click(at: pTop, in: w, modifiers: .command)
        try await ctx.waitUntil("⌘-click on the top row picks it (\(arm))", timeout: 3) { workspace.liveState.selection.contains { $0.id.uuidString == top } }
        ctx.expect(shown() == t["c"], "⌘-click doesn't show the page (\(arm))", shown() ?? "nil")
        let pBottom = try await point(bottom)
        await E2EInput.click(at: pBottom, in: w, modifiers: .shift)
        try await ctx.waitUntil("⇧-click on the bottom row picks all three (\(arm))", timeout: 3) { workspace.liveState.selection.count == 3 }
        await clearSelection()

        // A press on a control inside the row (its lock, on the hovered row) is that control's only: b isn't shown.
        let fb = try ctx.unwrap(await ctx.rowFrame(d, t["b"]), "row b")
        await E2EInput.hover(to: NSPoint(x: fb.midX, y: fb.midY), in: w)
        try await ctx.waitUntil("b's lock shows on the hovered row (\(arm))", timeout: 3) { E2EViewFrames.frame("tabRow.lock.\(t["b"])", in: w) != nil }
        await ctx.sleep(0.3)
        let pageB = try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == t["b"] }, "page b")
        let lock = try ctx.unwrap(E2EViewFrames.frame("tabRow.lock.\(t["b"])", in: w), "b's lock")
        await E2EInput.click(at: NSPoint(x: lock.midX, y: lock.midY), in: w)
        try await ctx.waitUntil("clicking b's lock locks b (\(arm))", timeout: 3) { pageB.locked }
        await ctx.sleep(0.4)
        ctx.expect(shown() == t["c"], "clicking b's lock doesn't show b (\(arm))", shown() ?? "nil")
        app.actions.toggleLock(pageB)
        try await ctx.waitUntil("b unlocked (\(arm))", timeout: 2) { !pageB.locked }
        await ctx.sleep(0.6)

        // A click into the window while another window has the keys.
        let front = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 200, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        front.isReleasedWhenClosed = false
        ctx.onCleanup { front.close() }
        front.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("another window has the keys (\(arm))", timeout: 2) { !w.isKeyWindow }
        let pb2 = try await point(t["b"])
        await E2EInput.click(at: pb2, in: w)
        let through = await ctx.poll(timeout: 2) { shown() == t["b"] }
        front.close()
        w.makeKeyAndOrderFront(nil)
        ctx.expect(through, "a click on b's row while another window has the keys shows b (\(arm))", shown() ?? "nil")
        await ctx.sleep(0.6)

        // A double-click: its first click shows the page, the second renames it.
        let pr = try await point(t["c"])
        await E2EInput.click(at: pr, in: w, clickCount: 2)
        try await ctx.waitUntil("a double-click on c's row renames it (\(arm))", timeout: 3) { app.sidebar.renamingTabID?.uuidString == t["c"] }
        ctx.expect(shown() == t["c"], "its first click showed c (\(arm))", shown() ?? "nil")
        // A click on the renamed row's icon ends the rename and is a click (it shows c again after b was put in front).
        await d.e2eSelectTab(id: t["b"])
        try await ctx.waitUntil("b shown during c's rename (\(arm))", timeout: 3) { shown() == t["b"] }
        ctx.expect(app.sidebar.renamingTabID?.uuidString == t["c"], "c is still being renamed after b was shown (\(arm))",
                   app.sidebar.renamingTabID?.uuidString ?? "nil")
        let fc = try ctx.unwrap(await ctx.rowFrame(d, t["c"]), "row c")
        await E2EInput.click(at: NSPoint(x: fc.minX + 22, y: fc.midY), in: w)
        try await ctx.waitUntil("a click on c's icon ends the rename and shows c (\(arm))", timeout: 3) {
          app.sidebar.renamingTabID == nil && shown() == t["c"]
        }
        app.sidebar.renamingTabID = nil
        await ctx.sleep(0.6)
      }

      // With Full Keyboard Access on, the pill is a keyboard stop in both arms: the `ButtonStyle` button, as before (Tab
      // stops on it with its focus ring, Space presses it).
      FullKeyboardAccess.shared.override = true
      for old in [true, false] {
        let arm = old ? "old" : "new"
        TabRowView.pillPressTracking = old
        TabRowView.pillStylesDrawn = [:]
        await d.e2eSelectWorkspace(id: other.ws)
        try await ctx.waitUntil("the other workspace in front (\(arm), keyboard access)", timeout: 5) { app.currentWorkspace?.id.uuidString == other.ws }
        await d.e2eSelectWorkspace(id: t.ws)
        try await ctx.waitUntil("the workspace in front (\(arm), keyboard access)", timeout: 5) { app.currentWorkspace === workspace }
        await ctx.sleep(0.3)
        let drawn = TabRowView.pillStylesDrawn ?? [:]
        // No row drew the tap button (with keyboard navigation on, the arm changes nothing, so the rows may not draw their
        // pills again at all; that they take it is checked live below).
        ctx.expect(drawn[false] == nil,
                   "with Full Keyboard Access on, the rows' pills are the keyboard-stop ButtonStyle button (\(arm))", "\(drawn)")
      }
      // Turned off and on again while the rows are shown: they follow it at once.
      TabRowView.pillStylesDrawn = [:]
      FullKeyboardAccess.shared.override = false
      try await ctx.waitUntil("the rows in view take Full Keyboard Access going off", timeout: 2) {
        (TabRowView.pillStylesDrawn ?? [:])[false, default: 0] >= 3
      }
      TabRowView.pillStylesDrawn = [:]
      FullKeyboardAccess.shared.override = true
      try await ctx.waitUntil("the rows in view take Full Keyboard Access coming on", timeout: 2) {
        (TabRowView.pillStylesDrawn ?? [:])[true, default: 0] >= 3
      }
    }
  }
}

/// Pages the app has let go of that the engine is still closing: its open pages (not its own internal ones; a page counts
/// until its close is done) beyond the pages the app has a browser for. None with the mock engine.
@MainActor
private enum RenameCloses {
  static func pagesClosing(_ ctx: E2EContext, _ app: AppState) -> Int {
    let held = app.runtime.loadedPageCount
    return (DewEngineBootstrap.openPageCount(ctx.engine) ?? held) - held
  }

  /// The engine's windows on hand (one per page, its own too; a closed page's goes at most 1 s after it).
  static func engineWindows() -> Set<ObjectIdentifier> {
    Set(NSApp.windows.filter { DewEngineBootstrap.isGhostWindow($0) }.map(ObjectIdentifier.init))
  }

  static func describe(_ ctx: E2EContext, _ app: AppState) -> String {
    "app's pages \(app.runtime.loadedPageCount), engine's open pages \(DewEngineBootstrap.openPageCount(ctx.engine).map(String.init) ?? "-"), "
      + "engine windows \(engineWindows().count)"
  }
}

/// The rename test's trace: from the double-click on, every change to `renamingTabID`, to the window's first
/// responder and to the key window, and what each mouse-down and -up hit, with times from the first mouse-down. Observed
/// as they happen (the rename through Observation, the keys through KVO and the key window's notice) and sampled on every
/// turn of the main run loop too, so a change inside the click helper's own settle still shows. It only records; the
/// test says it on a failure.
@MainActor
private final class RenameTrace {
  private let app: AppState
  private weak var window: NSWindow?
  private let names: [String: String]
  private var lines: [(ns: UInt64, text: String)] = []
  private var origin: UInt64?
  private let startNs = e2eNowNs()
  private var last: (rename: String, responder: String, key: String)?
  private var monitor: Any?
  private var keyObserver: NSObjectProtocol?
  private var responderObservation: NSKeyValueObservation?
  private var loopObserver: CFRunLoopObserver?
  private var stopped = false

  init(_ app: AppState, _ window: NSWindow, names: [String: String]) {
    self.app = app
    self.window = window
    self.names = names
    sample("start")
    watchRename()
    responderObservation = window.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.sample("kvo") }
    }
    keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil) { [weak self] note in
      let key = (note.object as? NSWindow).map { String(describing: type(of: $0)) } ?? "?"
      MainActor.assumeIsolated { self?.add("key window became \(key)"); self?.sample("key") }
    }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
      MainActor.assumeIsolated { self?.click(event) }
      return event
    }
    let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.allActivities.rawValue, true, 0) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.sample("turn") }
    }
    loopObserver = observer
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
  }

  func stop() {
    guard !stopped else { return }
    stopped = true
    if let monitor { NSEvent.removeMonitor(monitor) }
    if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
    responderObservation?.invalidate()
    if let loopObserver { CFRunLoopRemoveObserver(CFRunLoopGetMain(), loopObserver, .commonModes) }
    monitor = nil; keyObserver = nil; responderObservation = nil; loopObserver = nil
  }

  /// Logs the trace and captures the window, before the test's cleanup takes its workspaces away.
  func report(_ ctx: E2EContext, _ window: NSWindow, _ engine: String) {
    sample("report")
    stop()
    let zero = origin ?? startNs
    ctx.log("rename trace (ms from the first mouse-down; \(engine)):")
    for line in lines {
      ctx.log(String(format: "  rename trace %+8.1f ", (Double(line.ns) - Double(zero)) / 1e6) + line.text)
    }
    ctx.capture(window, "rename-failure-before-cleanup")
  }

  private func add(_ text: String) {
    guard !stopped else { return }
    lines.append((e2eNowNs(), text))
  }

  private func name(_ id: UUID?) -> String {
    guard let id else { return "nil" }
    return names.first { $0.value == id.uuidString }?.key ?? "other page"
  }

  private func responder() -> String {
    guard let r = window?.firstResponder else { return "nil" }
    var text = String(describing: type(of: r))
    if let editor = r as? NSTextView, let field = editor.delegate as? NSView {
      text += "(\(type(of: field))\(field.isHiddenOrHasHiddenAncestor ? ", hidden" : ""))"
    }
    return text
  }

  private func keyWindow() -> String {
    guard let key = NSApp.keyWindow else { return "none" }
    return key === window ? "the test's window" : String(describing: type(of: key))
  }

  /// Records what changed since the last look.
  private func sample(_ via: String) {
    guard !stopped else { return }
    let now = (rename: name(app.sidebar.renamingTabID), responder: responder(), key: keyWindow())
    defer { last = now }
    guard let last else {
      add("at start: renaming \(now.rename), keys \(now.responder), key window \(now.key), shown page \(name(app.focusedTab?.id))")
      return
    }
    if now.rename != last.rename { add("renaming \(last.rename) → \(now.rename) (\(via))") }
    if now.responder != last.responder { add("keys \(last.responder) → \(now.responder) (\(via))") }
    if now.key != last.key { add("key window \(last.key) → \(now.key) (\(via))") }
  }

  /// Observation's change notice comes before the change: the value is read on the next turn, and the watch armed again.
  private func watchRename() {
    guard !stopped else { return }
    withObservationTracking { _ = app.sidebar.renamingTabID } onChange: { [weak self] in
      // On the main thread, which sets it: when the change came, even one undone in the same turn.
      MainActor.assumeIsolated { self?.add("renaming about to change") }
      DispatchQueue.main.async { MainActor.assumeIsolated { self?.sample("observed"); self?.watchRename() } }
    }
  }

  private func click(_ event: NSEvent) {
    guard !stopped, let window, event.window === window else { return }
    if event.type == .leftMouseDown, origin == nil { origin = e2eNowNs() }
    let frame = window.contentView?.superview
    var hit = frame?.hitTest(event.locationInWindow)
    var chain: [String] = []
    while let view = hit, chain.count < 5 { chain.append(String(describing: type(of: view))); hit = view.superview }
    let kind = event.type == .leftMouseDown ? "down" : "up"
    add("mouse-\(kind) \(event.clickCount) hit \(chain.joined(separator: " < ")); workspace "
        + "\(app.currentWorkspace?.title ?? "none"), shown page \(name(app.focusedTab?.id))")
    sample("click")
  }
}

