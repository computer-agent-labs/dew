#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Speed: Classic sidebar's flip keeps the list's tables and the rows both sidebars have,
/// and only the rows one of them has come or go (`TabListController.keepRowsAcrossSwitch`). `DEW_CLASSIC_SWITCH_RELOAD=1`
/// (or an earlier switch of the lane) makes every row again, as before: then every flip counts a reload.
extension UISuites {
  func addSidebarClassicSwitchTests(_ s: E2ESuite) {
    s.test("sidebar: Classic sidebar flipped 3 times each way with 60 pages keeps the rows both sidebars have, and every flip shows the right rows",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let was = app.preferences.lockedSectionForTests
      ctx.onCleanup {
        app.preferences.lockedSectionForTests = was
        await E2EInput.settle(0.3)
      }
      app.preferences.lockedSectionForTests = true
      let t = try await ctx.workspace(d, "Classic flip", tree: (1...60).map { ("\($0)", []) })
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      try await ctx.waitUntil("every page has a row", timeout: 5) {
        t.order.allSatisfy { UUID(uuidString: $0).flatMap(list.rowIndex(ofTab:)) != nil }
      }
      // Three side pages (Main gets its title, Side its button), and the first four locked (above the line with the
      // Locked section; where they are already, so both sidebars have the pages in the same order).
      for id in t.order.suffix(3) { if let tab = UUID(uuidString: id).flatMap(app.findTab) { app.actions.toggleTabInSideView(tab) } }
      for id in t.order.prefix(4) {
        let tab = try ctx.unwrap(UUID(uuidString: id).flatMap(app.findTab), "page")
        if !tab.locked { app.actions.toggleLock(tab, notify: false) }
      }
      await ctx.sleep(0.3)   // past the list's tidy-up after a change
      ctx.expectEqual(list.rowsMismatchFreshReading(), [], "with the Locked section: the right rows")
      // A kept cell draws the sidebar it's in: the first locked page's lock shows without the pointer under Classic
      // sidebar, and only with it in the Locked section (`TabRowView.showsLock`). The pointer stays off the list.
      // The row is the active one: a row's lock is tagged for this test only on the row in front or under the pointer
      // (`.uiAnchor(…, when: isActiveRow || hovered)`), and the pointer stays off the list. Being active doesn't show the
      // lock (`showsLock` reads the hover and the section, not the selection).
      let firstLocked = try ctx.unwrap(t.order.first, "first page")
      let firstTab = try ctx.unwrap(UUID(uuidString: firstLocked).flatMap(app.findTab), "first page")
      app.actions.goToTab(firstTab)
      try await ctx.waitUntil("the first locked page is the active row", timeout: 3) {
        firstTab.isActiveInTabList(appletOpen: false)
      }
      let lockID = "tabRow.lock.\(firstLocked)"
      await E2EInput.hover(to: NSPoint(x: w.frame.width * 0.6, y: w.frame.height * 0.5), in: w)

      let keeps0 = SidebarCellCounters.classicSwitchKeeps, reloads0 = SidebarCellCounters.classicSwitchReloads
      let made0 = SidebarCellCounters.cellsMade, configures0 = SidebarCellCounters.configures
      let changed0 = SidebarCellCounters.classicSwitchRowsChanged
      var flips = 0
      for round in 1...3 {
        for locked in [false, true] {
          let mode = locked ? "Locked section" : "Classic sidebar"
          app.preferences.lockedSectionForTests = locked
          flips += 1
          ctx.expect(LockedSection.isEnabled == locked, "round \(round), \(mode): the switch took")
          // At once (the flip's own pass), then after the list's tidy-up.
          ctx.expectEqual(list.rowsMismatchFreshReading(), [], "round \(round), \(mode): the right rows at once")
          await ctx.sleep(0.3)
          ctx.expectEqual(list.rowsMismatchFreshReading(), [], "round \(round), \(mode): still the right rows")
          try await ctx.waitUntil("round \(round), \(mode): the locked page's lock \(locked ? "only on hover" : "shows")",
                                  timeout: 2) { (E2EViewFrames.visibleFrame(lockID, in: w) != nil) == !locked }
          if !locked {
            ctx.expect(!list.rows.contains { $0.debugID == "actions" }, "round \(round), \(mode): no hairline row")
          } else {
            ctx.expect(list.rows.contains { $0.debugID == "actions" }, "round \(round), \(mode): the hairline row")
          }
        }
      }
      let keeps = SidebarCellCounters.classicSwitchKeeps - keeps0, reloads = SidebarCellCounters.classicSwitchReloads - reloads0
      let windows = app.services.windows.open.filter { $0.dragController.tabList != nil }.count
      ctx.log("\(flips) flips (\(windows) window(s)): \(keeps) kept, \(reloads) made again; rows that came or went "
              + "\(SidebarCellCounters.classicSwitchRowsChanged - changed0), cells made \(SidebarCellCounters.cellsMade - made0), "
              + "cells configured \(SidebarCellCounters.configures - configures0)"
              + (SidebarDragFixes.classicSwitchReloads ? " (DEW_CLASSIC_SWITCH_RELOAD: every flip made again)" : ""))
      ctx.metric("ui.classic_flip_reloads", Double(reloads), unit: "count")
      ctx.metric("ui.classic_flip_configures", Double(SidebarCellCounters.configures - configures0), unit: "count")
      if SidebarDragFixes.classicSwitchReloads {
        ctx.expectEqual(reloads, flips * windows, "with the switch on, every flip makes the rows again")
        ctx.expectEqual(keeps, 0, "and none keeps them")
      } else {
        ctx.expectEqual(reloads, 0, "no flip makes the rows again")
        ctx.expectEqual(keeps, flips * windows, "every flip keeps the rows both sidebars have")
      }
    }

    // The flip keeps the rows, and an unlocked subpage of a locked page becomes a page Clear
    // closes with nothing of its own changed (`LockedSection.isClearTarget` goes by the switch). Hovering Clear right
    // after the flip strikes its title through, the pointer never on it. With every row reading Clear's hover first it
    // holds as is; with rows that read the hover only once they are a target, every row reads
    // the switch whatever its lock (`TabRowView.struckByCleanUp`). The titles as drawn: `SidebarCellCounters.titlesStruck`.
    s.test("sidebar: right after Classic sidebar's flip, hovering Clean up strikes through an unlocked subpage of a locked page",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let was = app.preferences.lockedSectionForTests
      ctx.onCleanup {
        app.sidebar.hoveringCleanUp = false
        SidebarCellCounters.titlesStruck = nil
        app.preferences.lockedSectionForTests = was
        await E2EInput.settle(0.3)
      }
      app.preferences.lockedSectionForTests = true
      let t = try await ctx.workspace(d, "Classic flip Clear", tree: [("P", ["c"]), ("r", [])])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: t.ws) }
      @MainActor func page(_ name: String) throws -> BrowserTab {
        try ctx.unwrap(UUID(uuidString: t[name]).flatMap(app.findTab), "page \(name)")
      }
      let parent = try page("P"), child = try page("c"), other = try page("r")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      // P locked (above the line, with its subpage c, which stays unlocked), P open, r under the line: Clear stays on.
      if !parent.locked { app.actions.toggleLock(parent, notify: false) }
      if parent.collapseChildren { app.actions.toggleCollapse(parent) }
      try await ctx.waitUntil("P locked above the line with its unlocked subpage c; r under it", timeout: 3) {
        parent.locked && !child.locked && LockedSection.contains(child) && LockedSection.isClearTarget(other)
          && [parent, child, other].allSatisfy { list.rowIndex(ofTab: $0.id) != nil }
      }
      ctx.expect(!LockedSection.isClearTarget(child), "with the Locked section, Clear leaves c")
      // The pointer off the list, for the whole test: c's row is never hovered, and nothing else of c changes.
      let content = try ctx.unwrap(w.contentView, "content view")
      await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
      app.sidebar.hoveringCleanUp = false
      await ctx.sleep(0.5)   // every row drawn with the Locked section

      app.preferences.lockedSectionForTests = false
      ctx.expect(!LockedSection.isEnabled, "Classic sidebar took")
      ctx.expect(LockedSection.isClearTarget(child), "with Classic sidebar, Clear closes c")
      await ctx.sleep(0.3)   // past the flip's own pass and the list's tidy-up (the rows kept)
      ctx.expectEqual(child.liveState.sidebarHover, .none, "c's row was never hovered")
      SidebarCellCounters.titlesStruck = [:]
      app.sidebar.hoveringCleanUp = true
      try await ctx.waitUntil("Clean up's hover strikes r through", timeout: 2) {
        SidebarCellCounters.titlesStruck?[other.id] == true
      }
      try await ctx.waitUntil("and c, the locked page's unlocked subpage, without its row hovered first", timeout: 2) {
        SidebarCellCounters.titlesStruck?[child.id] == true
      }
      ctx.capture(w, "classic-flip-clear-hover")
      ctx.expect(SidebarCellCounters.titlesStruck?[parent.id] != true, "not the locked page P")
      app.sidebar.hoveringCleanUp = false
      try await ctx.waitUntil("the hover's end takes c's strike off", timeout: 2) {
        SidebarCellCounters.titlesStruck?[child.id] == false
      }
    }
  }
}
