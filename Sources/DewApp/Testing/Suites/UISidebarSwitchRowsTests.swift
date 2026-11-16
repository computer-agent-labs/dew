import AppKit
import ApplicationServices
import DewCore

/// A workspace switch gives the row views the list's tables have their new rows in place
/// (`TabListController.giveRowsInPlace`), so a row's hosting view doesn't leave the window and join it again (with an
/// assistive app on, each one joining renders its row for its accessibility focus there and then).
/// `DEW_SWITCH_ROWS_REATTACH=1` (or an earlier switch of the lane): every row goes and comes, as before.
extension UISuites {
  func addSidebarSwitchRowsTests(_ s: E2ESuite) {
    s.test("sidebar: a workspace switch gives the rows in view their new rows in place, and the list and its accessibility read the new workspace's pages in order",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      if !app.layout.showLeftPanel || app.layout.leftPanelFloatingEnabled { app.setLeftPanel(showing: true, floating: false) }
      // Two workspaces of 12 pages (the rows in view are the same places in both), and one of 20.
      let a = try await ctx.workspace(d, "Switch rows A", tree: (1...12).map { ("a\($0)", []) })
      let b = try await ctx.workspace(d, "Switch rows B", tree: (1...12).map { ("b\($0)", []) })
      let c = try await ctx.workspace(d, "Switch rows C", tree: (1...20).map { ("c\($0)", []) })
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")

      /// The page rows the app's accessibility tree lists, in its order (the rows' `tabRow.<page id>` identifiers).
      func accessibleRows() -> [String] {
        var out: [String] = []
        var seen = 0
        func walk(_ e: AXUIElement, _ depth: Int) {
          seen += 1
          guard depth < 40, seen < 20000 else { return }
          var v: CFTypeRef?
          if AXUIElementCopyAttributeValue(e, kAXIdentifierAttribute as CFString, &v) == .success, let id = v as? String,
             id.hasPrefix("tabRow."), let page = UUID(uuidString: String(id.dropFirst("tabRow.".count))) {
            out.append(page.uuidString)
          }
          guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v) == .success, let kids = v as? [AXUIElement] else { return }
          for k in kids { walk(k, depth + 1) }
        }
        walk(AXUIElementCreateApplication(getpid()), 0)
        return out
      }

      @MainActor func go(to t: E2ETree, _ label: String) async throws -> Int {
        let joined0 = SidebarCellCounters.rowHostsJoinedWindow
        await d.e2eSelectWorkspace(id: t.ws)
        try await ctx.waitUntil("\(label): its pages listed", timeout: 5) {
          t.order.allSatisfy { UUID(uuidString: $0).flatMap(list.rowIndex(ofTab:)) != nil }
        }
        await ctx.sleep(0.3)   // past the list's tidy-up after a change
        let joined = SidebarCellCounters.rowHostsJoinedWindow - joined0
        ctx.expectEqual(list.rowsMismatchFreshReading(), [], "\(label): every row shows its own row")
        // Accessibility: the page rows it lists are this workspace's, in its order, none of the last one's.
        let read = accessibleRows()
        let order = t.order.map { $0.uppercased() }
        ctx.expect(!read.isEmpty, "\(label): accessibility lists page rows")
        ctx.expect(read.allSatisfy(order.contains), "\(label): accessibility lists only this workspace's pages: \(read.count) listed")
        let positions = read.compactMap { order.firstIndex(of: $0) }
        ctx.expect(positions == positions.sorted(), "\(label): accessibility lists them in the list's order")
        ctx.expect(Set(read).count == read.count, "\(label): each page once")
        ctx.log("\(label): \(joined) row hosting view(s) joined the window, \(read.count) page rows in accessibility")
        return joined
      }

      _ = try await go(to: a, "to A (setup)")
      _ = accessibleRows()   // accessibility on from here, as with an assistive app
      var sameCount = 0
      for round in 1...3 {
        sameCount += try await go(to: b, "round \(round), A → B")
        sameCount += try await go(to: a, "round \(round), B → A")
      }
      let toLonger = try await go(to: c, "A → C (more pages)")
      let toShorter = try await go(to: a, "C → A")
      ctx.metric("ui.switch_row_hosts_joined", Double(sameCount), unit: "count")
      if SidebarDragFixes.switchRowsReattach {
        // As before: every row in view leaves the window and joins it again.
        ctx.expect(sameCount > 0, "with DEW_SWITCH_ROWS_REATTACH, the rows' views join the window again on every switch: \(sameCount)")
      } else {
        ctx.expectEqual(sameCount, 0, "between two 12-page workspaces, no row's view leaves the window and joins it again")
        // To a longer list only the rows past the shorter one's end (in view) are made; back, none.
        ctx.expect(toLonger <= 8, "to a longer workspace, only the rows past the shorter list's end join: \(toLonger)")
        ctx.expectEqual(toShorter, 0, "to a shorter workspace, none joins")
      }
    }
  }
}
