#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import QuartzCore
import DewCore

private final class Turns { var commits = 0; var shownAt: Int?; var rowsAt: Int? }

/// Speed: closing the shown page shows the next page before the list's row pass (the closed
/// row's fade, the folder cards). `DEW_CLOSE_ROW_FIRST=1` (or an earlier switch of the lane) leaves it to the app's
/// next-turn refresh, as before: then the order is logged, not checked.
extension UISuites {
  func addSidebarCloseTests(_ s: E2ESuite) {
    s.test("sidebar: D on the shown page shows the next page within the key's turn, before the row pass; the row still fades out; Z brings it back",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try ctx.require(app.preferences.enableAnimations, "animations enabled")
      try await ctx.env.ensureForeground(w)
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let done = try ctx.unwrap(system.env.shortcuts.shortcuts(for: .doneMainPage).first, "mark as done's keys")
      let undos = system.env.shortcuts.shortcuts(for: .undoLastAction)
      let undo = try ctx.unwrap(undos.first { $0.modifiers == done.modifiers && $0.key == ShortcutKey("z") } ?? undos.first, "undo's keys")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let t = try await ctx.workspace(d, "Close shows next", tree: [("a", []), ("b", []), ("c", []), ("e", [])])
      let shown = try ctx.unwrap(UUID(uuidString: t["b"]).flatMap(app.findTab), "page b")
      let expectedNext = try ctx.unwrap(UUID(uuidString: t["c"]).flatMap(app.findTab), "page c")
      try await ctx.clickRow(d, w, t["b"])
      _ = try await ctx.readyBrowser(d, w, t["b"])
      // The next page is loaded too: its view can be attached at once (a cold page's would be made first).
      await d.e2eSelectTab(id: t["c"])
      _ = try await ctx.readyBrowser(d, w, t["c"])
      try await ctx.clickRow(d, w, t["b"])
      try await ctx.waitUntil("b shown", timeout: 3) { app.displayedPrimaryTab === shown }
      // The pointer leaves the list (a hovered row is tinted like a highlighted one).
      let content = try ctx.unwrap(w.contentView, "content view")
      await E2EInput.move(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
      try await ctx.waitUntil("rows at rest", timeout: 2) {
        list.tables.allSatisfy { table in
          (0..<table.numberOfRows).allSatisfy { table.rowView(atRow: $0, makeIfNecessary: false)?.layer?.animationKeys()?.isEmpty ?? true }
        }
      }
      let closedIndex = try ctx.unwrap(list.rowIndex(ofTab: shown.id), "b's row")
      let (table, closedRow) = try ctx.unwrap(list.place(ofRow: closedIndex), "b's table")
      let closedRect = table.rect(ofRow: closedRow)

      await ctx.sleep(0.15)   // past the click's 0.1 s: D's refresh is a next-turn one, not the app's wait

      // After each commit of the window from D on (order 2,000,001, as `LagSwitchProbe`): the first one that shows the next
      // page, selected, displayed and its view in the window, and whether a row pass had run by then. The observer goes on
      // just before D, with nothing awaited between them, so the turns of the sleep above aren't counted.
      let turns = Turns()
      @MainActor func nextAttached() -> Bool {
        guard app.mainPaneTab === expectedNext, app.displayedPrimaryTab === expectedNext,
              let view = app.runtime.browser(for: expectedNext)?.view else { return false }
        return view.window === w && !view.isHiddenOrHasHiddenAncestor
      }
      let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue,
                                                        true, 2_000_001) { _, _ in
        MainActor.assumeIsolated {
          guard turns.shownAt == nil || turns.rowsAt == nil else { return }
          turns.commits += 1
          if turns.shownAt == nil, nextAttached() { turns.shownAt = turns.commits }
          if turns.rowsAt == nil, list.rowIndex(ofTab: shown.id) == nil { turns.rowsAt = turns.commits }
        }
      }
      CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
      ctx.onCleanup { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
      let showsBefore = SidebarCellCounters.closeShowsFirst, lateBefore = SidebarCellCounters.rowPassesBeforeNextShown
      // Each refresh that changed what the panes show (`AppState.refreshDisplayedTabs`): the next page is shown once.
      let panesBefore = SwitchCost.stats["refresh.changedPanes"]?.count ?? 0
      let inPassBefore = SwitchCost.stats["refresh.inPass"]?.count ?? 0
      LagInput.pressNow(done, in: w)   // D, handled before anything else of the app runs
      try await ctx.waitUntil("the row pass ran", timeout: 3, poll: 0.002) { list.rowIndex(ofTab: shown.id) == nil }
      ctx.expect(shown.liveState.pendingDeletion, "D marked the shown page as done")
      ctx.expect(app.mainPaneTab === expectedNext, "the next page is the one under it, as before",
                 "\(app.mainPaneTab.map { $0 === expectedNext ? "c" : "another page" } ?? "none")")
      let drawn = await Self.sampleClosedPlace(table, rect: closedRect)
      try await ctx.waitUntil("the next page shown", timeout: 3, poll: 0.002) { turns.shownAt != nil }
      CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
      let first = !SidebarDragFixes.closeRowFirst
      let byList = SidebarCellCounters.closeShowsFirst - showsBefore
      let panesChanged = (SwitchCost.stats["refresh.changedPanes"]?.count ?? 0) - panesBefore
      let appInPass = (SwitchCost.stats["refresh.inPass"]?.count ?? 0) - inPassBefore
      ctx.log("next page shown at commit \(turns.shownAt.map(String.init) ?? "-"), rows at commit \(turns.rowsAt.map(String.init) ?? "-"); "
              + "row passes with the closed page still shown: \(SidebarCellCounters.rowPassesBeforeNextShown - lateBefore); shown first by "
              + "the list: \(byList); refreshes that changed the panes: \(panesChanged); app's in-pass refreshes: \(appInPass)" + (first ? "" : " (DEW_CLOSE_ROW_FIRST: the old order)"))
      if first {
        ctx.expectEqual(turns.shownAt, 1, "the next page is selected, displayed and attached at the key's own commit")
        ctx.expectEqual(SidebarCellCounters.rowPassesBeforeNextShown - lateBefore, 0, "every row pass ran with the next page already shown")
        // Shown by the list, or by the app's own refresh when that already runs before the commit (its in-pass block,
        // `refresh.inPass`: it can run first in the same slot, and the list's then has nothing left to do). Either way
        // once, at the key's commit, ahead of the row pass.
        if appInPass == 0 {
          ctx.expectEqual(byList, 1, "the list showed it, once")
        } else {
          ctx.expect(byList <= 1, "the list showed it at most once (the app's in-pass refresh can come first)", "\(byList)")
        }
        ctx.expectEqual(panesChanged, 1, "the next page shown once, by one refresh")
      }
      ctx.expect(drawn > 1, "the closed row still fades out in its place", "\(drawn) rows there at most")

      // Z: the page comes back, in its place, shown.
      await LagInput.press(undo, in: w)
      try await ctx.waitUntil("Z brings the page back", timeout: 3) {
        !shown.liveState.pendingDeletion && (app.currentWorkspace?.tabs.contains(shown) ?? false) && list.rowIndex(ofTab: shown.id) == closedIndex
      }
      try await ctx.waitUntil("and shows it", timeout: 3) { app.mainPaneTab === shown && app.displayedPrimaryTab === shown }

      // D within 0.1 s of another page's refresh (a side page switched, ↓): the app waits for the burst to stop, and the
      // list leaves the next page to that wait.
      await ctx.sleep(0.3)
      let showsBurst = SidebarCellCounters.closeShowsFirst
      let asked = ProcessInfo.processInfo.systemUptime
      app.refreshDisplayedTabs(nextTurn: true)   // what a switch asks for
      await ctx.sleep(0.02)                      // its refresh ran, on the next turn
      let inBurst = ProcessInfo.processInfo.systemUptime - asked < 0.08
      LagInput.pressNow(done, in: w)
      try await ctx.waitUntil("after the wait, the next page shown", timeout: 3) {
        shown.liveState.pendingDeletion && app.displayedPrimaryTab != nil && app.displayedPrimaryTab === app.mainPaneTab
      }
      if inBurst {
        ctx.expectEqual(SidebarCellCounters.closeShowsFirst - showsBurst, 0, "within 0.1 s of a switch, the list doesn't show it sooner")
      } else {
        ctx.log("D came 0.08 s or more after the switch (a slow run): the burst isn't checked")
      }
    }
  }

  /// The most rows drawn over a closed row's place at once in the 0.3 s after its row pass: the next row sliding up, and
  /// the closed row fading out under it. The fading row is a picture of it on the table's layer (`TabListController`'s
  /// fade-out ghost, animating `dew.fadeOut`) since the list stopped asking NSTableView for its fade; a row view still
  /// counts, for a list that fades that way.
  @MainActor
  static func sampleClosedPlace(_ table: NSTableView, rect: NSRect) async -> Int {
    CATransaction.flush()
    let place = rect.insetBy(dx: 0, dy: 2)
    var overlapping = 0
    let t0 = CACurrentMediaTime()
    while CACurrentMediaTime() - t0 < 0.3 {
      let views = table.subviews.filter { $0 is NSTableRowView && !$0.isHidden && $0.frame.intersects(place) }
      let fading = (table.layer?.sublayers ?? []).filter {
        $0.animation(forKey: "dew.fadeOut") != nil && $0.frame.intersects(place) && hasInk($0.contents)
      }
      overlapping = max(overlapping, views.count + fading.count)
      try? await Task.sleep(nanoseconds: 4_000_000)
    }
    return overlapping
  }

  /// A layer's picture has something drawn in it (not an empty or clear image).
  @MainActor
  private static func hasInk(_ contents: Any?) -> Bool {
    guard let contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { return false }
    let image = contents as! CGImage   // swiftlint:disable:this force_cast
    let width = 32, height = 8
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
      guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    return drawn && stride(from: 3, to: pixels.count, by: 4).contains { pixels[$0] > 8 }
  }
}
