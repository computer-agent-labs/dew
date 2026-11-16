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
  }
}
