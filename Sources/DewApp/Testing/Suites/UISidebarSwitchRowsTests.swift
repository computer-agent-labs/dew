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

      func axChildren(_ o: NSObject) -> [NSObject] {
        let sel = #selector(NSView.accessibilityChildren)
        guard o.responds(to: sel), let kids = o.perform(sel)?.takeUnretainedValue() as? [Any] else { return [] }
        return kids.compactMap { $0 as? NSObject }
      }
      func axIdentifier(_ o: NSObject) -> String? {
        let sel = #selector(NSView.accessibilityIdentifier)
        guard o.responds(to: sel) else { return nil }
        return o.perform(sel)?.takeUnretainedValue() as? String
      }
      /// The pages each row in view gives accessibility (its `tabRow.<page id>` elements), by row, top to bottom: what
      /// VoiceOver reads, in the table's order.
      @MainActor func accessiblePagesByRow() throws -> [(row: Int, pages: [String])] {
        let table = try ctx.unwrap(list.table, "Main's table")
        let range = table.rows(in: table.visibleRect)
        var out: [(Int, [String])] = []
        for i in range.location..<(range.location + range.length) {
          guard let rowView = table.rowView(atRow: i, makeIfNecessary: false) else { continue }
          var pages: [String] = []
          var seen = 0
          func walk(_ o: NSObject, _ depth: Int) {
            seen += 1
            guard depth < 30, seen < 2000 else { return }
            if let id = axIdentifier(o), id.hasPrefix("tabRow."), let page = UUID(uuidString: String(id.dropFirst("tabRow.".count))) {
              pages.append(page.uuidString)
            }
            for k in axChildren(o) { walk(k, depth + 1) }
          }
          walk(rowView, 0)
          out.append((i, pages))
        }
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
        // Accessibility: each page row in view reads its own page (the one the list has there), nothing else; together
        // they're this workspace's pages in its order.
        let order = t.order.map { $0.uppercased() }
        var read: [String] = []
        for (row, pages) in try accessiblePagesByRow() {
          let expected = list.rows.indices.contains(row) ? list.rows[row].id.tabID?.uuidString : nil
          ctx.expectEqual(pages, expected.map { [$0] } ?? [], "\(label): row \(row) reads its own page and only it")
          read += pages
        }
        ctx.expect(!read.isEmpty, "\(label): accessibility reads page rows")
        let positions = read.compactMap { order.firstIndex(of: $0) }
        ctx.expect(positions.count == read.count && positions == positions.sorted() && Set(read).count == read.count,
                   "\(label): accessibility reads only this workspace's pages, each once, in the list's order")
        ctx.log("\(label): \(joined) row hosting view(s) joined the window, \(read.count) page rows read by accessibility")
        return joined
      }

      // As an assistive app does: read the app's accessibility tree, so SwiftUI keeps its elements from here on (it makes
      // none without a client).
      var axSeen = 0
      func axWalk(_ e: AXUIElement, _ depth: Int) {
        axSeen += 1
        guard depth < 40, axSeen < 20000 else { return }
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v) == .success, let kids = v as? [AXUIElement] else { return }
        for k in kids { axWalk(k, depth + 1) }
      }
      axWalk(AXUIElementCreateApplication(getpid()), 0)
      await ctx.sleep(0.2)
      _ = try await go(to: a, "to A (setup)")
      let given0 = SidebarCellCounters.switchRowsGivenInPlace
      var sameCount = 0
      for round in 1...3 {
        sameCount += try await go(to: b, "round \(round), A → B")
        sameCount += try await go(to: a, "round \(round), B → A")
      }
      let toLonger = try await go(to: c, "A → C (more pages)")
      let table = try ctx.unwrap(list.table, "Main's table")
      let cFits = table.numberOfRows > 0 && table.rect(ofRow: 0).minY >= table.visibleRect.minY
        && table.rect(ofRow: table.numberOfRows - 1).maxY <= table.visibleRect.maxY
      let toShorter = try await go(to: a, "C → A")
      ctx.metric("ui.switch_row_hosts_joined", Double(sameCount), unit: "count")
      if SidebarDragFixes.switchRowsReattach {
        // As before: every row in view leaves the window and joins it again.
        ctx.expect(sameCount > 0, "with DEW_SWITCH_ROWS_REATTACH, the rows' views join the window again on every switch: \(sameCount)")
      } else {
        ctx.expect(SidebarCellCounters.switchRowsGivenInPlace > given0, "the switches gave the rows in view their new rows in place")
        ctx.expectEqual(sameCount, 0, "between two 12-page workspaces, no row's view leaves the window and joins it again")
        // To a longer list only the rows past the shorter one's end (in view) are made; back, none (when C's rows all
        // fit: otherwise scrolling to its active page recycles A's top rows, as before).
        if cFits {
          ctx.expect(toLonger <= 8, "to a longer workspace, only the rows past the shorter list's end join: \(toLonger)")
          ctx.expectEqual(toShorter, 0, "to a shorter workspace, none joins")
        }
      }
    }
  }
}
